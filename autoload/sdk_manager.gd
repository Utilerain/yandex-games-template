extends Node

## SDKManager — единственная точка доступа к Playgama Bridge SDK (autoload "Bridge").
##
## Игровой код не должен обращаться к Bridge напрямую — только через этот менеджер.
## Обязанности:
##  - единый трекер причин паузы и тишины (реклама, потеря фокуса окна/вкладки,
##    сворачивание страницы, пауза/аудио-состояние платформы);
##  - пауза дерева сцены и глушение шины Master на время блокировки с сохранением
##    исходного состояния и корректным восстановлением;
##  - межплатформенная локализация (язык платформы -> TranslationServer);
##  - реклама (Interstitial / Rewarded) с чётким разделением исходов;
##  - send_game_ready() для сигнала готовности игры платформе;
##  - облачные сохранения через Bridge.storage с локальным фолбэком
##    (user://save_data.json) и настройками игрока (AudioServer, вибрация);
##  - лидерборды (отправка очков, топ игроков, позиция игрока).
##
## Автозагрузка имеет process_mode = ALWAYS, поэтому продолжает работать,
## когда дерево сцены поставлено на паузу.

# ==============================================================
#  СИГНАЛЫ
# ==============================================================

## Окно/страница получила или потеряла фокус (true = фокус получен).
signal focus_changed(focused: bool)

## Игра поставлена на паузу и заглушена (true) либо состояние восстановлено (false).
signal pause_lock_changed(is_locked: bool)

## Interstitial открыт (на весь экран, игра заблокирована).
signal interstitial_started

## Interstitial завершён: success = true закрыт нормально, false — показ не удался.
signal interstitial_closed(success: bool)

## Награда за Rewarded-рекламу подтверждена платформой.
signal ad_rewarded

## Rewarded-реклама закрыта: rewarded = true — награда выдана,
## false — реклама закрыта без награды.
signal ad_closed(rewarded: bool)

## Ошибка или недоступность рекламы (обоих типов).
signal ad_error(message: String)

## Данные сохранения загружены: success = true — из облака или локального
## кэша, false — ничего не найдено, применены значения по умолчанию.
signal save_loaded(success: bool)

## Результат записи в Bridge, либо локальной записи при отсутствии Bridge.storage.
## Несколько ожидающих сохранений объединяются в один запрос.
signal save_saved(success: bool)

## Настройки игрока изменены или применены к AudioServer.
signal settings_changed

## Очки отправлены в лидерборд: success = true — платформа приняла.
signal leaderboard_score_submitted(success: bool, error_message: String, submitted_score: int)

## Таблица лидеров загружена (success, нормализованные записи, текст ошибки).
signal leaderboard_entries_loaded(success: bool, entries: Array[Dictionary], error_message: String)

## Позиция и результат игрока в таблице (success, rank, score, текст ошибки).
signal leaderboard_player_rank_loaded(success: bool, rank: int, score: int, error_message: String)

# ==============================================================
#  ПРИЧИНЫ БЛОКИРОВКИ ПАУЗЫ И ЗВУКА
# ==============================================================

const _LOCK_REASON_INTERSTITIAL: String = "interstitial"
const _LOCK_REASON_REWARDED: String = "rewarded"
const _LOCK_REASON_WINDOW_FOCUS: String = "window_focus"
const _LOCK_REASON_PAGE_VISIBILITY: String = "page_visibility"
const _LOCK_REASON_PLATFORM_PAUSE: String = "platform_pause"
const _LOCK_REASON_PLATFORM_AUDIO: String = "platform_audio"

# ==============================================================
#  ТРЕКЕР БЛОКИРОВКИ (ПАУЗА + ЗВУК)
# ==============================================================

var _lock_reasons: Dictionary = {}
var _is_locked: bool = false
var _pre_lock_paused: bool = false
var _pre_lock_master_muted: bool = false

var _window_focused: bool = true
var _page_visible: bool = true

var _master_bus_index: int = -1

# ==============================================================
#  РЕКЛАМА (INTERSTITIAL / REWARDED)
# ==============================================================

var _interstitial_active: bool = false
var _rewarded_active: bool = false
var _rewarded_granted: bool = false

# ==============================================================
#  ГОТОВНОСТЬ ИГРЫ И ЛОКАЛЬ
# ==============================================================

const FALLBACK_LOCALE: String = "en"

var _game_ready_sent: bool = false

# ==============================================================
#  СОХРАНЕНИЯ И НАСТРОЙКИ ИГРОКА
# ==============================================================

const SAVE_STORAGE_KEY: String = "save_data"
const SAVE_LOCAL_PATH: String = "user://save_data.json"
const SAVE_VERSION: int = 1
const CACHE_PENDING_KEY: String = "_pending_bridge_sync"

const DEFAULT_MUSIC_VOLUME: float = 0.8
const DEFAULT_SFX_VOLUME: float = 0.8
const DEFAULT_VIBRATION_ENABLED: bool = true
const MAX_VIBRATION_DURATION_MS: int = 10000

var _save_data: Dictionary = {}
var _load_in_progress: bool = false
var _save_in_progress: bool = false
var _save_revision: int = 0
var _queued_save: Dictionary = {}

var _music_bus_index: int = -1
var _sfx_bus_index: int = -1

# ==============================================================
#  ЛИДЕРБОРДЫ
# ==============================================================

const MAX_TOP_COUNT: int = 100
const RANK_LOOKUP_ENTRIES_LIMIT: int = 100

var _entries_fetch_in_progress: bool = false
var _pending_top_count: int = 10
var _pending_include_user: bool = true
var _pending_rank_lookup: bool = false

# JS-коллбэки браузерных событий (создаются только на web).
var _js_on_visibility_change: JavaScriptObject = null
var _js_on_window_blur: JavaScriptObject = null
var _js_on_window_focus: JavaScriptObject = null


func _ready() -> void:
	# Автозагрузка обязана работать даже при get_tree().paused = true.
	process_mode = Node.PROCESS_MODE_ALWAYS
	_cache_bus_indexes()
	_install_browser_listeners()
	_connect_bridge_signals()
	_apply_platform_language()
	_save_data = _default_save_data()


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_WM_WINDOW_FOCUS_OUT, NOTIFICATION_APPLICATION_FOCUS_OUT:
			_set_window_focus(false)
		NOTIFICATION_WM_WINDOW_FOCUS_IN, NOTIFICATION_APPLICATION_FOCUS_IN:
			_set_window_focus(true)


func is_pause_locked() -> bool:
	return _is_locked


func get_platform_id() -> String:
	if Bridge.platform == null:
		return "unknown"
	return _variant_to_string(Bridge.platform.id, "unknown")


func get_platform_language() -> String:
	if Bridge.platform == null:
		return ""
	return _variant_to_string(Bridge.platform.language, "")


func _cache_bus_indexes() -> void:
	_master_bus_index = AudioServer.get_bus_index("Master")
	if _master_bus_index < 0:
		push_warning("SDKManager: audio bus 'Master' not found")
	_music_bus_index = AudioServer.get_bus_index("Music")
	_sfx_bus_index = AudioServer.get_bus_index("SFX")
	if _music_bus_index < 0 or _sfx_bus_index < 0:
		push_warning("SDKManager: audio bus 'Music' or 'SFX' not found, check default_bus_layout.tres")


# --------------------------------------------------------------
#  Фокус окна: нотификации Godot (десктоп/веб) + JS-события браузера
# --------------------------------------------------------------

func _set_window_focus(focused: bool) -> void:
	if focused == _window_focused:
		return
	_window_focused = focused
	focus_changed.emit(focused)
	if focused:
		_remove_lock_reason(_LOCK_REASON_WINDOW_FOCUS)
	else:
		_add_lock_reason(_LOCK_REASON_WINDOW_FOCUS)


func _install_browser_listeners() -> void:
	# На web дублируем нотификации Godot через события страницы:
	# visibilitychange (сворачивание вкладки/страницы), blur и focus окна.
	if not OS.has_feature("web"):
		return
	_js_on_visibility_change = JavaScriptBridge.create_callback(_on_js_visibility_change)
	_js_on_window_blur = JavaScriptBridge.create_callback(_on_js_window_blur)
	_js_on_window_focus = JavaScriptBridge.create_callback(_on_js_window_focus)
	var window: JavaScriptObject = JavaScriptBridge.get_interface("window")
	if window != null:
		window.addEventListener("blur", _js_on_window_blur)
		window.addEventListener("focus", _js_on_window_focus)
	var document: JavaScriptObject = JavaScriptBridge.get_interface("document")
	if document != null:
		document.addEventListener("visibilitychange", _js_on_visibility_change)


func _on_js_visibility_change(_args: Array) -> void:
	var document: JavaScriptObject = JavaScriptBridge.get_interface("document")
	if document == null:
		return
	var is_visible: bool = not bool(document.hidden)
	if is_visible == _page_visible:
		return
	_page_visible = is_visible
	if _page_visible:
		_remove_lock_reason(_LOCK_REASON_PAGE_VISIBILITY)
	else:
		_add_lock_reason(_LOCK_REASON_PAGE_VISIBILITY)


func _on_js_window_blur(_args: Array) -> void:
	_set_window_focus(false)


func _on_js_window_focus(_args: Array) -> void:
	_set_window_focus(true)


# --------------------------------------------------------------
#  Состояние платформы: аудио и пауза от хоста (Yandex SDK и т.п.)
# --------------------------------------------------------------

func _connect_bridge_signals() -> void:
	if Bridge.platform != null:
		Bridge.platform.audio_state_changed.connect(_on_bridge_audio_state_changed)
		Bridge.platform.pause_state_changed.connect(_on_bridge_pause_state_changed)
	if Bridge.advertisement != null:
		Bridge.advertisement.interstitial_state_changed.connect(_on_bridge_interstitial_state_changed)
		Bridge.advertisement.rewarded_state_changed.connect(_on_bridge_rewarded_state_changed)


func _on_bridge_audio_state_changed(is_enabled: Variant) -> void:
	# Реагируем только на изменения: стартовая блокировка автоплея браузера
	# не должна ставить игру на паузу до первого клика игрока.
	if bool(is_enabled):
		_remove_lock_reason(_LOCK_REASON_PLATFORM_AUDIO)
	else:
		_add_lock_reason(_LOCK_REASON_PLATFORM_AUDIO)


func _on_bridge_pause_state_changed(is_paused: Variant) -> void:
	if bool(is_paused):
		_add_lock_reason(_LOCK_REASON_PLATFORM_PAUSE)
	else:
		_remove_lock_reason(_LOCK_REASON_PLATFORM_PAUSE)


# --------------------------------------------------------------
#  Единый трекер причин блокировки
# --------------------------------------------------------------

func _add_lock_reason(reason: String) -> void:
	_lock_reasons[reason] = true
	_update_lock_state()


func _remove_lock_reason(reason: String) -> void:
	if not _lock_reasons.has(reason):
		return
	_lock_reasons.erase(reason)
	_update_lock_state()


func _update_lock_state() -> void:
	var should_lock: bool = not _lock_reasons.is_empty()
	if should_lock == _is_locked or not is_inside_tree():
		return
	_is_locked = should_lock
	if _is_locked:
		# Сохраняем исходное состояние паузы и шины Master, чтобы
		# корректно вернуть их после снятия всех причин блокировки.
		_pre_lock_paused = get_tree().paused
		_pre_lock_master_muted = _master_bus_index >= 0 and AudioServer.is_bus_mute(_master_bus_index)
		get_tree().paused = true
		if _master_bus_index >= 0:
			AudioServer.set_bus_mute(_master_bus_index, true)
		print("SDKManager: game locked (paused + muted), reasons: %s" % ", ".join(_lock_reasons.keys()))
	else:
		get_tree().paused = _pre_lock_paused
		if _master_bus_index >= 0:
			AudioServer.set_bus_mute(_master_bus_index, _pre_lock_master_muted)
		print("SDKManager: game unlocked, state restored")
	pause_lock_changed.emit(_is_locked)


# --------------------------------------------------------------
#  Реклама: Interstitial
# --------------------------------------------------------------

func is_interstitial_supported() -> bool:
	if Bridge.advertisement == null:
		return false
	return _variant_to_bool(Bridge.advertisement.is_interstitial_supported, false)


func show_interstitial(placement: String = "") -> void:
	if _interstitial_active or _rewarded_active:
		print("SDKManager: another ad is already active, interstitial request ignored")
		return
	if not is_interstitial_supported():
		ad_error.emit("Interstitial is not supported on this platform")
		return
	_interstitial_active = true
	var js_placement: Variant = placement if not placement.is_empty() else null
	Bridge.advertisement.show_interstitial(js_placement)


func _on_bridge_interstitial_state_changed(state: Variant) -> void:
	match _variant_to_string(state, ""):
		Bridge.InterstitialState.LOADING, Bridge.InterstitialState.OPENED:
			# Игра блокируется уже на этапе загрузки рекламы: показ идёт
			# поверх игры, кадры не должны обновляться.
			_add_lock_reason(_LOCK_REASON_INTERSTITIAL)
			if _variant_to_string(state, "") == Bridge.InterstitialState.OPENED:
				interstitial_started.emit()
		Bridge.InterstitialState.CLOSED:
			_interstitial_active = false
			_remove_lock_reason(_LOCK_REASON_INTERSTITIAL)
			interstitial_closed.emit(true)
		Bridge.InterstitialState.FAILED:
			_interstitial_active = false
			_remove_lock_reason(_LOCK_REASON_INTERSTITIAL)
			interstitial_closed.emit(false)
			ad_error.emit("Interstitial failed to load or show")


# --------------------------------------------------------------
#  Реклама: Rewarded
# --------------------------------------------------------------

func is_rewarded_supported() -> bool:
	if Bridge.advertisement == null:
		return false
	return _variant_to_bool(Bridge.advertisement.is_rewarded_supported, false)


func show_rewarded(placement: String = "") -> void:
	if _interstitial_active or _rewarded_active:
		print("SDKManager: another ad is already active, rewarded request ignored")
		return
	if not is_rewarded_supported():
		ad_error.emit("Rewarded ad is not supported on this platform")
		return
	_rewarded_active = true
	_rewarded_granted = false
	var js_placement: Variant = placement if not placement.is_empty() else null
	Bridge.advertisement.show_rewarded(js_placement)


func _on_bridge_rewarded_state_changed(state: Variant) -> void:
	match _variant_to_string(state, ""):
		Bridge.RewardedState.LOADING, Bridge.RewardedState.OPENED:
			_add_lock_reason(_LOCK_REASON_REWARDED)
		Bridge.RewardedState.REWARDED:
			_rewarded_granted = true
			ad_rewarded.emit()
		Bridge.RewardedState.CLOSED:
			_rewarded_active = false
			_remove_lock_reason(_LOCK_REASON_REWARDED)
			# Исходы строго разделены: ad_closed(rewarded=true) — награда выдана,
			# ad_closed(rewarded=false) — реклама закрыта без награды.
			ad_closed.emit(_rewarded_granted)
			_rewarded_granted = false
		Bridge.RewardedState.FAILED:
			_rewarded_active = false
			_rewarded_granted = false
			_remove_lock_reason(_LOCK_REASON_REWARDED)
			ad_error.emit("Rewarded ad failed to load or show")


# --------------------------------------------------------------
#  Готовность игры (защита от повторного вызова)
# --------------------------------------------------------------

func send_game_ready() -> void:
	if _game_ready_sent:
		print("SDKManager: game ready has already been sent, call ignored")
		return
	_game_ready_sent = true
	if Bridge.platform != null:
		Bridge.platform.send_message(Bridge.PlatformMessage.GAME_READY)
		print("SDKManager: game ready sent")


# --------------------------------------------------------------
#  Язык и локализация
# --------------------------------------------------------------

func _apply_platform_language() -> void:
	# Применяется в _ready() автозагрузки — до создания основного UI.
	var raw_language: Variant = Bridge.platform.language if Bridge.platform != null else null
	var locale: String = _normalize_locale(_variant_to_string(raw_language, ""))
	TranslationServer.set_locale(locale)
	print("SDKManager: platform language '%s' applied as locale '%s'" % [_variant_to_string(raw_language, ""), locale])


func _normalize_locale(raw: String) -> String:
	# Нормализация кода локали: "ru-RU" -> "ru", "en_US" -> "en", мусор -> "en".
	var code: String = raw.strip_edges().to_lower()
	if code.contains("-"):
		code = code.get_slice("-", 0)
	elif code.contains("_"):
		code = code.get_slice("_", 0)
	if code.length() != 2:
		return FALLBACK_LOCALE
	for i in range(code.length()):
		if code[i] < "a" or code[i] > "z":
			return FALLBACK_LOCALE
	return code


# --------------------------------------------------------------
#  Структура сохранения
# --------------------------------------------------------------
# Сохранение хранит и игровые данные (включая лучший результат), и
# стандартные настройки игрока:
# {
#   "save_version": 1,
#   "best_score": 0,            <- лучший результат/очки
#   "best_score_extra": "",     <- доп. данные последнего лучшего результата
#   "game_data": {},            <- произвольные данные игры
#   "settings": {
#     "music_volume": 0.8,      <- 0.0..1.0
#     "sfx_volume": 0.8,        <- 0.0..1.0
#     "vibration_enabled": true
#   }
# }

func _default_save_data() -> Dictionary:
	return {
		"save_version": SAVE_VERSION,
		"best_score": 0,
		"best_score_extra": "",
		"game_data": {},
		"settings": {
			"music_volume": DEFAULT_MUSIC_VOLUME,
			"sfx_volume": DEFAULT_SFX_VOLUME,
			"vibration_enabled": DEFAULT_VIBRATION_ENABLED,
		},
	}


func _sanitize_save_data(raw: Variant) -> Dictionary:
	# Защита от битого JSON, отсутствующих ключей и неверных типов:
	# собираем результат заново поверх значений по умолчанию.
	var result: Dictionary = _default_save_data()
	if typeof(raw) != TYPE_DICTIONARY:
		return result
	var data: Dictionary = raw

	if typeof(data.get("best_score")) == TYPE_INT or typeof(data.get("best_score")) == TYPE_FLOAT:
		result["best_score"] = maxi(_variant_to_int(data["best_score"], 0), 0)

	result["best_score_extra"] = _variant_to_string(data.get("best_score_extra", ""), "")

	if typeof(data.get("game_data")) == TYPE_DICTIONARY:
		result["game_data"] = (data["game_data"] as Dictionary).duplicate(true)

	if typeof(data.get("settings")) == TYPE_DICTIONARY:
		var settings: Dictionary = data["settings"]
		var result_settings: Dictionary = result["settings"]
		result_settings["music_volume"] = _variant_to_clamped_float(settings.get("music_volume"), DEFAULT_MUSIC_VOLUME)
		result_settings["sfx_volume"] = _variant_to_clamped_float(settings.get("sfx_volume"), DEFAULT_SFX_VOLUME)
		result_settings["vibration_enabled"] = _variant_to_bool(settings.get("vibration_enabled"), DEFAULT_VIBRATION_ENABLED)

	return result


# --------------------------------------------------------------
#  Доступ к данным сохранения
# --------------------------------------------------------------

func get_save_data() -> Dictionary:
	return _save_data.duplicate(true)


func get_game_data() -> Dictionary:
	var game_data: Variant = _save_data.get("game_data")
	if typeof(game_data) == TYPE_DICTIONARY:
		return (game_data as Dictionary).duplicate(true)
	return {}


func get_best_score() -> int:
	return _variant_to_int(_save_data.get("best_score"), 0)


func get_music_volume() -> float:
	return _get_settings_dict().get("music_volume", DEFAULT_MUSIC_VOLUME)


func get_sfx_volume() -> float:
	return _get_settings_dict().get("sfx_volume", DEFAULT_SFX_VOLUME)


func get_vibration_enabled() -> bool:
	return _variant_to_bool(_get_settings_dict().get("vibration_enabled"), DEFAULT_VIBRATION_ENABLED)


func _get_settings_dict() -> Dictionary:
	var settings: Variant = _save_data.get("settings")
	if typeof(settings) == TYPE_DICTIONARY:
		return settings
	var defaults: Dictionary = _default_save_data()["settings"]
	_save_data["settings"] = defaults
	return defaults


# --------------------------------------------------------------
#  Загрузка: облако (Bridge.storage) -> локальный кэш -> дефолты
# --------------------------------------------------------------

func load_game_data() -> void:
	if _load_in_progress:
		print("SDKManager: data load already in progress, call ignored")
		return
	var local_data: Dictionary = _read_local_cache()
	if local_data.get(CACHE_PENDING_KEY, false):
		_finish_load_from_local_cache(local_data)
		return
	if Bridge.storage == null:
		push_warning("SDKManager: Bridge.storage is unavailable")
		_finish_load_from_local_cache(local_data)
		return
	_load_in_progress = true
	# try_parse_json = true: значения в облачном хранилище хранятся строками
	# JSON, плагин сам восстановит словарь.
	Bridge.storage.get(SAVE_STORAGE_KEY, _on_cloud_data_loaded.bind(_save_revision), true)


func _on_cloud_data_loaded(success: bool, value: Variant, revision: int) -> void:
	if revision != _save_revision:
		# Пока Bridge загружал старую копию, игра уже сохранила новые данные.
		_load_in_progress = false
		save_loaded.emit(true)
		return
	if success and typeof(value) == TYPE_DICTIONARY and not (value as Dictionary).is_empty():
		# Облако — источник истины: применяем и синхронизируем локальный кэш.
		_save_data = _sanitize_save_data(value)
		_apply_audio_settings()
		_write_local_cache(_save_data)
		settings_changed.emit()
		_load_in_progress = false
		save_loaded.emit(true)
	else:
		_finish_load_from_local_cache(_read_local_cache())


func _finish_load_from_local_cache(local_data: Dictionary) -> void:
	if local_data.is_empty():
		# Ничего не найдено ни в облаке, ни локально — старт с дефолтов.
		_save_data = _default_save_data()
		_apply_audio_settings()
		settings_changed.emit()
		_load_in_progress = false
		save_loaded.emit(false)
		return
	_save_data = _sanitize_save_data(local_data)
	_apply_audio_settings()
	settings_changed.emit()
	_load_in_progress = false
	save_loaded.emit(true)


# --------------------------------------------------------------
#  Сохранение: локальный JSON + Bridge.storage
# --------------------------------------------------------------

func save_game_data(data: Dictionary) -> void:
	# Сливает переданные ключи в секцию game_data текущего сохранения
	# и записывает сохранение целиком (локально + в облако).
	var merged_game_data: Dictionary = get_game_data()
	for key in data:
		merged_game_data[key] = data[key]
	_save_data["game_data"] = merged_game_data
	_persist_save_data()


func save_settings() -> void:
	# Публичный способ зафиксировать настройки (громкость/вибрация) в сохранении.
	_persist_save_data()


func _persist_save_data() -> void:
	_save_revision += 1
	var snapshot: Dictionary = _save_data.duplicate(true)
	var local_ok: bool = _write_local_cache(snapshot, true)
	if not local_ok:
		push_error("SDKManager: failed to write local save cache " + SAVE_LOCAL_PATH)
	if Bridge.storage == null:
		# Защитный путь: хранилище Bridge недоступно (не должно случаться
		# в игре), но локальный кэш уже записан.
		push_warning("SDKManager: Bridge.storage unavailable, only local cache written")
		save_saved.emit(local_ok)
		return
	_queued_save = snapshot
	_send_queued_save()


func _send_queued_save() -> void:
	if _save_in_progress or _queued_save.is_empty():
		return
	var snapshot: Dictionary = _queued_save
	_queued_save = {}
	_save_in_progress = true
	Bridge.storage.set(SAVE_STORAGE_KEY, snapshot, _on_cloud_save_finished.bind(snapshot))


func _on_cloud_save_finished(success: bool, snapshot: Dictionary) -> void:
	if success and _queued_save.is_empty():
		if not _write_local_cache(snapshot):
			push_error("SDKManager: failed to update local save cache " + SAVE_LOCAL_PATH)
	elif not success:
		push_error("SDKManager: cloud save rejected by Bridge.storage")
	save_saved.emit(success)
	_save_in_progress = false
	_send_queued_save()


# --------------------------------------------------------------
#  Локальный кэш сохранения (user://save_data.json)
# --------------------------------------------------------------

func _write_local_cache(data: Dictionary, pending_sync: bool = false) -> bool:
	var cache: Dictionary = data.duplicate()
	if pending_sync:
		cache[CACHE_PENDING_KEY] = true
	var file: FileAccess = FileAccess.open(SAVE_LOCAL_PATH, FileAccess.WRITE)
	if file == null:
		return false
	return file.store_string(JSON.stringify(cache, "\t"))


func _read_local_cache() -> Dictionary:
	if not FileAccess.file_exists(SAVE_LOCAL_PATH):
		return {}
	var file: FileAccess = FileAccess.open(SAVE_LOCAL_PATH, FileAccess.READ)
	if file == null:
		return {}
	var text: String = file.get_as_text()
	if text.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		# Битый JSON трактуем как отсутствие кэша.
		return {}
	return parsed


# --------------------------------------------------------------
#  Настройки игрока: громкость шин AudioServer и вибрация
# --------------------------------------------------------------

func set_music_volume(value: float) -> void:
	var clamped_value: float = _variant_to_clamped_float(value, DEFAULT_MUSIC_VOLUME)
	_get_settings_dict()["music_volume"] = clamped_value
	_set_bus_linear_volume(_music_bus_index, clamped_value)
	settings_changed.emit()


func set_sfx_volume(value: float) -> void:
	var clamped_value: float = _variant_to_clamped_float(value, DEFAULT_SFX_VOLUME)
	_get_settings_dict()["sfx_volume"] = clamped_value
	_set_bus_linear_volume(_sfx_bus_index, clamped_value)
	settings_changed.emit()


func set_vibration_enabled(enabled: bool) -> void:
	_get_settings_dict()["vibration_enabled"] = enabled
	settings_changed.emit()


func trigger_vibration(duration_ms: int) -> void:
	# Вибрация через navigator.vibrate; вне web и при выключенной
	# настройке вызов безопасно игнорируется.
	if not get_vibration_enabled():
		print("SDKManager: vibration disabled in player settings, skipped")
		return
	if not OS.has_feature("web"):
		print("SDKManager: vibration is only available in the web build, skipped")
		return
	var clamped_duration: int = clampi(duration_ms, 1, MAX_VIBRATION_DURATION_MS)
	var navigator: JavaScriptObject = JavaScriptBridge.get_interface("navigator")
	if navigator == null or typeof(navigator.vibrate) == TYPE_NIL:
		print("SDKManager: navigator.vibrate is not available in this browser")
		return
	navigator.vibrate(clamped_duration)


func _apply_audio_settings() -> void:
	# Применяем громкость к шинам Music и SFX (без записи в сохранение).
	_set_bus_linear_volume(_music_bus_index, get_music_volume())
	_set_bus_linear_volume(_sfx_bus_index, get_sfx_volume())


func _set_bus_linear_volume(bus_index: int, linear_volume: float) -> void:
	# 0.0 глушит шину через mute (не меняя громкость), остальное — через
	# linear_to_db. Настройки пользователя не затрагивают шину Master,
	# которую использует трекер блокировки.
	if bus_index < 0:
		return
	if linear_volume <= 0.0:
		AudioServer.set_bus_mute(bus_index, true)
		return
	AudioServer.set_bus_mute(bus_index, false)
	AudioServer.set_bus_volume_db(bus_index, linear_to_db(clampf(linear_volume, 0.0001, 1.0)))


# --------------------------------------------------------------
#  Лидерборды: доступность и авторизация
# --------------------------------------------------------------

func get_leaderboards_type() -> String:
	if Bridge.leaderboards == null:
		return Bridge.LeaderboardType.NOT_AVAILABLE
	var type_value: Variant = Bridge.leaderboards.type
	if typeof(type_value) != TYPE_STRING:
		return Bridge.LeaderboardType.NOT_AVAILABLE
	return type_value


func is_leaderboards_supported() -> bool:
	return get_leaderboards_type() != Bridge.LeaderboardType.NOT_AVAILABLE


func is_player_authorized() -> bool:
	if Bridge.player == null:
		return false
	return _variant_to_bool(Bridge.player.is_authorized, false)


# --------------------------------------------------------------
#  Лидерборды: отправка очков
# --------------------------------------------------------------

func submit_score(leaderboard_name: String, score: int, extra_data: String = "") -> void:
	# Яндекс хранит лучший результат сам, но шаблон дополнительно держит
	# лучший счёт в сохранении и не отправляет худший результат поверх
	# лучшего (защита и от гонок, и от случайных худших значений).
	if leaderboard_name.is_empty():
		_emit_score_submitted(false, "Leaderboard name is empty", score)
		return
	if not is_leaderboards_supported():
		_emit_score_submitted(false, "Leaderboards are not available on this platform", score)
		return
	if not is_player_authorized():
		_emit_score_submitted(false, "Player is not authorized", score)
		return
	if score < 0:
		score = 0
	var best_score: int = get_best_score()
	if score <= best_score:
		_emit_score_submitted(false, "Score %d is not better than the best result %d, submit skipped" % [score, best_score], score)
		return
	# Локальный лучший счёт обновляется только после подтверждения платформой,
	# чтобы сбой отправки не блокировал будущие попытки.
	Bridge.leaderboards.set_score(leaderboard_name, score, _on_score_submit_finished.bind(score, extra_data))


func _on_score_submit_finished(success: bool, submitted_score: int, extra_data: String) -> void:
	if success:
		_save_data["best_score"] = submitted_score
		_save_data["best_score_extra"] = extra_data
		_persist_save_data()
		print("SDKManager: score %d submitted" % submitted_score)
	else:
		push_error("SDKManager: leaderboard rejected score %d" % submitted_score)
	_emit_score_submitted(success, "" if success else "Platform rejected the score submission", submitted_score)


func _emit_score_submitted(success: bool, error_message: String, submitted_score: int) -> void:
	leaderboard_score_submitted.emit(success, error_message, submitted_score)


# --------------------------------------------------------------
#  Лидерборды: топ игроков
# --------------------------------------------------------------

func fetch_top_entries(leaderboard_name: String, top_count: int = 10, include_user: bool = true) -> void:
	if _entries_fetch_in_progress:
		push_warning("SDKManager: leaderboard request already in progress, call ignored")
		return
	if leaderboard_name.is_empty():
		_emit_entries_loaded(false, [], "Leaderboard name is empty")
		return
	if not is_leaderboards_supported():
		_emit_entries_loaded(false, [], "Leaderboards are not available on this platform")
		return
	if not is_player_authorized():
		_emit_entries_loaded(false, [], "Player is not authorized")
		return
	_entries_fetch_in_progress = true
	_pending_top_count = clampi(top_count, 1, MAX_TOP_COUNT)
	_pending_include_user = include_user
	_pending_rank_lookup = false
	Bridge.leaderboards.get_entries(leaderboard_name, _on_entries_received)


# --------------------------------------------------------------
#  Лидерборды: позиция и результат игрока
# --------------------------------------------------------------

func fetch_player_rank(leaderboard_name: String) -> void:
	if _entries_fetch_in_progress:
		push_warning("SDKManager: leaderboard request already in progress, call ignored")
		return
	if leaderboard_name.is_empty():
		_emit_player_rank_loaded(false, 0, 0, "Leaderboard name is empty")
		return
	if not is_leaderboards_supported():
		_emit_player_rank_loaded(false, 0, 0, "Leaderboards are not available on this platform")
		return
	if not is_player_authorized():
		_emit_player_rank_loaded(false, 0, 0, "Player is not authorized")
		return
	_entries_fetch_in_progress = true
	_pending_top_count = RANK_LOOKUP_ENTRIES_LIMIT
	_pending_include_user = true
	_pending_rank_lookup = true
	Bridge.leaderboards.get_entries(leaderboard_name, _on_entries_received)


# --------------------------------------------------------------
#  Лидерборды: нормализация ответа платформы
# --------------------------------------------------------------

func _on_entries_received(success: bool, raw_entries: Variant) -> void:
	_entries_fetch_in_progress = false
	var entries: Array[Dictionary] = []
	if not success:
		var message: String = "Failed to load leaderboard entries"
		if _pending_rank_lookup:
			_pending_rank_lookup = false
			_emit_player_rank_loaded(false, 0, 0, message)
		else:
			_emit_entries_loaded(false, [], message)
		return
	if typeof(raw_entries) == TYPE_ARRAY:
		var player_id: String = _current_player_id()
		for raw_entry: Variant in raw_entries:
			var entry: Dictionary = _normalize_entry(raw_entry, player_id)
			if not entry.is_empty():
				entries.append(entry)
	entries.sort_custom(_compare_entries_by_rank)

	if _pending_rank_lookup:
		_pending_rank_lookup = false
		var player_entry: Dictionary = _find_current_player_entry(entries)
		if player_entry.is_empty():
			# Безопасный фолбэк: игрок ещё не попал в таблицу или платформа
			# вернула пустое значение.
			_emit_player_rank_loaded(false, 0, 0, "Player is not in the leaderboard yet")
		else:
			_emit_player_rank_loaded(true, player_entry["rank"], player_entry["score"], "")
		return

	if not _pending_include_user:
		for i in range(entries.size() - 1, -1, -1):
			if entries[i].get("is_current_player", false):
				entries.remove_at(i)
	if entries.size() > _pending_top_count:
		entries.resize(_pending_top_count)
	_emit_entries_loaded(true, entries, "")


func _normalize_entry(raw_entry: Variant, player_id: String) -> Dictionary:
	# Единый формат записи: rank, player_name, score, is_current_player, avatar_url.
	if typeof(raw_entry) != TYPE_DICTIONARY:
		return {}
	var entry: Dictionary = raw_entry
	var entry_id: String = _variant_to_string(entry.get("id", ""))
	var score: int = maxi(_variant_to_int(entry.get("score", 0), 0), 0)
	var player_name: String = _variant_to_string(entry.get("name", ""), "")
	if player_name.is_empty():
		player_name = "Player"
	return {
		"rank": maxi(_variant_to_int(entry.get("rank", 0), 0), 0),
		"player_name": player_name,
		"score": score,
		"is_current_player": not player_id.is_empty() and not entry_id.is_empty() and entry_id == player_id,
		"avatar_url": _variant_to_string(entry.get("photo", ""), ""),
	}


func _find_current_player_entry(entries: Array[Dictionary]) -> Dictionary:
	for entry in entries:
		if entry.get("is_current_player", false):
			return entry
	return {}


func _compare_entries_by_rank(a: Dictionary, b: Dictionary) -> bool:
	return _variant_to_int(a.get("rank", 0), 0) < _variant_to_int(b.get("rank", 0), 0)


func _current_player_id() -> String:
	if Bridge.player == null:
		return ""
	return _variant_to_string(Bridge.player.id, "")


func _emit_entries_loaded(success: bool, entries: Array[Dictionary], error_message: String) -> void:
	leaderboard_entries_loaded.emit(success, entries, error_message)


func _emit_player_rank_loaded(success: bool, rank: int, score: int, error_message: String) -> void:
	leaderboard_player_rank_loaded.emit(success, rank, score, error_message)


# --------------------------------------------------------------
#  Безопасные конвертеры значений (защита от битых данных Bridge/JS)
# --------------------------------------------------------------

func _variant_to_string(value: Variant, default_value: String = "") -> String:
	if typeof(value) == TYPE_STRING:
		return value
	if value == null:
		return default_value
	return str(value)


func _variant_to_int(value: Variant, default_value: int = 0) -> int:
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT and is_finite(value):
		return int(value)
	return default_value


func _variant_to_bool(value: Variant, default_value: bool = false) -> bool:
	if typeof(value) == TYPE_BOOL:
		return value
	return default_value


func _variant_to_clamped_float(value: Variant, default_value: float) -> float:
	var result: float = default_value
	if typeof(value) == TYPE_FLOAT and is_finite(value):
		result = value
	elif typeof(value) == TYPE_INT:
		result = float(value)
	return clampf(result, 0.0, 1.0)
