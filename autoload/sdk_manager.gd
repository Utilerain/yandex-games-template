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
