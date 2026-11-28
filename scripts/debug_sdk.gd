extends Control

## Отладочная сцена SDKManager: проверка всех функций Playgama Bridge
## до отправки сборки на модерацию Яндекс Игр.
##
## Корневой узел имеет process_mode = ALWAYS (наследуется всеми дочерними
## узлами), поэтому интерфейс остаётся рабочим при get_tree().paused = true.
## Экранный лог выводит все сигналы SDKManager, состояние паузы/звука,
## применённые громкости, события фокуса и ответы лидербордов.

const LOG_MAX_LINES: int = 500
const LOG_TRUNCATED_LINES: int = 1

const TEST_TONE_DURATION_SEC: float = 0.6
const TEST_TONE_FADE_SEC: float = 0.05
const TEST_TONE_AMPLITUDE: float = 16384.0
const TEST_MUSIC_TONE_HZ: float = 440.0
const TEST_SFX_TONE_HZ: float = 880.0

const VIBRATION_TEST_DURATION_MS: int = 300
const DEFAULT_TOP_COUNT: int = 10

const COLOR_INFO: String = "9ad1ff"
const COLOR_EVENT: String = "9be49b"
const COLOR_WARN: String = "ffd27d"
const COLOR_ERROR: String = "ff9c9c"
const COLOR_DATA: String = "d9d3ff"

@onready var _platform_info: Label = %PlatformInfo
@onready var _btn_game_ready: Button = %BtnGameReady
@onready var _btn_interstitial: Button = %BtnInterstitial
@onready var _btn_rewarded: Button = %BtnRewarded
@onready var _btn_save_data: Button = %BtnSaveData
@onready var _btn_load_data: Button = %BtnLoadData
@onready var _music_slider: HSlider = %MusicSlider
@onready var _music_value: Label = %MusicValue
@onready var _sfx_slider: HSlider = %SfxSlider
@onready var _sfx_value: Label = %SfxValue
@onready var _vibration_toggle: CheckButton = %VibrationToggle
@onready var _btn_vibration_test: Button = %BtnVibrationTest
@onready var _btn_music_tone: Button = %BtnMusicTone
@onready var _btn_sfx_tone: Button = %BtnSfxTone
@onready var _leaderboard_name: LineEdit = %LeaderboardName
@onready var _score_spinbox: SpinBox = %ScoreSpinbox
@onready var _btn_submit_score: Button = %BtnSubmitScore
@onready var _btn_load_top: Button = %BtnLoadTop
@onready var _btn_player_rank: Button = %BtnPlayerRank
@onready var _log_label: RichTextLabel = %LogLabel

var _music_player: AudioStreamPlayer = null
var _sfx_player: AudioStreamPlayer = null
var _log_line_count: int = 0


func _ready() -> void:
	_create_test_audio_players()
	_connect_sdk_signals()
	_connect_ui_signals()
	_sync_settings_ui()
	_refresh_platform_info()
	_log("Debug scene ready, SDKManager initialized", COLOR_EVENT)
	# Шаблонный порядок запуска: загрузка сохранения и сигнал готовности игры
	# платформе. В реальной игре send_game_ready() вызывается, когда главный
	# UI (меню) готов к взаимодействию.
	SDKManager.load_game_data()
	SDKManager.send_game_ready()


# --------------------------------------------------------------
#  Подключение сигналов SDKManager (весь экранной лог)
# --------------------------------------------------------------

func _connect_sdk_signals() -> void:
	SDKManager.interstitial_started.connect(_on_sdk_interstitial_started)
	SDKManager.interstitial_closed.connect(_on_sdk_interstitial_closed)
	SDKManager.ad_rewarded.connect(_on_sdk_ad_rewarded)
	SDKManager.ad_closed.connect(_on_sdk_ad_closed)
	SDKManager.ad_error.connect(_on_sdk_ad_error)
	SDKManager.save_loaded.connect(_on_sdk_save_loaded)
	SDKManager.save_saved.connect(_on_sdk_save_saved)
	SDKManager.focus_changed.connect(_on_sdk_focus_changed)
	SDKManager.pause_lock_changed.connect(_on_sdk_pause_lock_changed)
	SDKManager.settings_changed.connect(_on_sdk_settings_changed)
	SDKManager.leaderboard_score_submitted.connect(_on_sdk_score_submitted)
	SDKManager.leaderboard_entries_loaded.connect(_on_sdk_entries_loaded)
	SDKManager.leaderboard_player_rank_loaded.connect(_on_sdk_player_rank_loaded)


func _on_sdk_interstitial_started() -> void:
	_refresh_platform_info()
	_log("Interstitial opened, game paused and muted", COLOR_EVENT)


func _on_sdk_interstitial_closed(success: bool) -> void:
	_refresh_platform_info()
	if success:
		_log("Interstitial closed normally", COLOR_EVENT)
	else:
		_log("Interstitial closed with failure", COLOR_WARN)


func _on_sdk_ad_rewarded() -> void:
	_log("Reward granted", COLOR_EVENT)


func _on_sdk_ad_closed(rewarded: bool) -> void:
	_refresh_platform_info()
	if rewarded:
		_log("Rewarded ad closed WITH reward", COLOR_EVENT)
	else:
		_log("Rewarded ad closed WITHOUT reward", COLOR_WARN)


func _on_sdk_ad_error(message: String) -> void:
	_refresh_platform_info()
	_log("Ad error: %s" % message, COLOR_ERROR)


func _on_sdk_save_loaded(success: bool) -> void:
	if success:
		_log("Save data loaded (cloud or local cache)", COLOR_EVENT)
	else:
		_log("No save data found, defaults applied", COLOR_WARN)
	_log("Save contents: %s" % JSON.stringify(SDKManager.get_save_data(), "  "), COLOR_DATA)


func _on_sdk_save_saved(success: bool) -> void:
	if success:
		_log("Save data written locally and to cloud storage", COLOR_EVENT)
	else:
		_log("Cloud save failed (local cache was still updated)", COLOR_ERROR)


func _on_sdk_focus_changed(focused: bool) -> void:
	if focused:
		_log("Window focus IN", COLOR_WARN)
	else:
		_log("Window focus OUT", COLOR_WARN)


func _on_sdk_pause_lock_changed(is_locked: bool) -> void:
	_refresh_platform_info()
	if is_locked:
		_log("Game LOCKED: tree paused + Master bus muted (reasons: active)", COLOR_WARN)
	else:
		_log("Game UNLOCKED: previous pause/mute state restored", COLOR_WARN)


func _on_sdk_settings_changed() -> void:
	_sync_settings_ui()
	_refresh_platform_info()
	_log("Settings applied: music=%.2f, sfx=%.2f, vibration=%s" % [
		SDKManager.get_music_volume(),
		SDKManager.get_sfx_volume(),
		str(SDKManager.get_vibration_enabled()),
	], COLOR_INFO)


func _on_sdk_score_submitted(success: bool, error_message: String, submitted_score: int) -> void:
	if success:
		_log("Score %d submitted successfully" % submitted_score, COLOR_EVENT)
	else:
		_log("Score %d NOT submitted: %s" % [submitted_score, error_message], COLOR_ERROR)


func _on_sdk_entries_loaded(success: bool, entries: Array[Dictionary], error_message: String) -> void:
	if not success:
		_log("Top entries failed: %s" % error_message, COLOR_ERROR)
		return
	_log("Top entries loaded (%d):" % entries.size(), COLOR_EVENT)
	for entry in entries:
		var marker: String = " <- player" if bool(entry.get("is_current_player", false)) else ""
		_log("  #%d %s — %d%s" % [
			entry.get("rank", 0),
			entry.get("player_name", "Player"),
			entry.get("score", 0),
			marker,
		], COLOR_DATA)


func _on_sdk_player_rank_loaded(success: bool, rank: int, score: int, error_message: String) -> void:
	if success:
		_log("Player rank: #%d, score %d" % [rank, score], COLOR_EVENT)
	else:
		_log("Player rank unavailable: %s" % error_message, COLOR_WARN)


# --------------------------------------------------------------
#  UI: подключение и обработчики
# --------------------------------------------------------------

func _connect_ui_signals() -> void:
	_btn_game_ready.pressed.connect(_on_game_ready_pressed)
	_btn_interstitial.pressed.connect(_on_interstitial_pressed)
	_btn_rewarded.pressed.connect(_on_rewarded_pressed)
	_btn_save_data.pressed.connect(_on_save_data_pressed)
	_btn_load_data.pressed.connect(_on_load_data_pressed)
	_music_slider.value_changed.connect(_on_music_slider_changed)
	_sfx_slider.value_changed.connect(_on_sfx_slider_changed)
	_vibration_toggle.toggled.connect(_on_vibration_toggled)
	_btn_vibration_test.pressed.connect(_on_vibration_test_pressed)
	_btn_music_tone.pressed.connect(_on_music_tone_pressed)
	_btn_sfx_tone.pressed.connect(_on_sfx_tone_pressed)
	_btn_submit_score.pressed.connect(_on_submit_score_pressed)
	_btn_load_top.pressed.connect(_on_load_top_pressed)
	_btn_player_rank.pressed.connect(_on_player_rank_pressed)


func _on_game_ready_pressed() -> void:
	SDKManager.send_game_ready()


func _on_interstitial_pressed() -> void:
	SDKManager.show_interstitial()


func _on_rewarded_pressed() -> void:
	SDKManager.show_rewarded()


func _on_save_data_pressed() -> void:
	var test_data: Dictionary = {
		"test_string": "hello_%d" % (randi() % 1000),
		"test_number": randi() % 10000,
		"test_array": [1, 2, 3],
		"updated_at": Time.get_datetime_string_from_system(),
	}
	_log("Saving test data: %s" % JSON.stringify(test_data), COLOR_INFO)
	SDKManager.save_game_data(test_data)


func _on_load_data_pressed() -> void:
	SDKManager.load_game_data()


func _on_music_slider_changed(value: float) -> void:
	SDKManager.set_music_volume(value)


func _on_sfx_slider_changed(value: float) -> void:
	SDKManager.set_sfx_volume(value)


func _on_vibration_toggled(pressed: bool) -> void:
	SDKManager.set_vibration_enabled(pressed)


func _on_vibration_test_pressed() -> void:
	SDKManager.trigger_vibration(VIBRATION_TEST_DURATION_MS)


func _on_music_tone_pressed() -> void:
	_play_test_tone(_music_player)


func _on_sfx_tone_pressed() -> void:
	_play_test_tone(_sfx_player)


func _on_submit_score_pressed() -> void:
	SDKManager.submit_score(_get_leaderboard_name(), int(_score_spinbox.value))


func _on_load_top_pressed() -> void:
	SDKManager.fetch_top_entries(_get_leaderboard_name(), DEFAULT_TOP_COUNT, true)


func _on_player_rank_pressed() -> void:
	SDKManager.fetch_player_rank(_get_leaderboard_name())


func _get_leaderboard_name() -> String:
	return _leaderboard_name.text.strip_edges()


# --------------------------------------------------------------
#  Синхронизация UI с состоянием SDKManager
# --------------------------------------------------------------

func _sync_settings_ui() -> void:
	# set_*_no_signal, чтобы не зациклить сигнал settings_changed.
	var music_volume: float = SDKManager.get_music_volume()
	var sfx_volume: float = SDKManager.get_sfx_volume()
	_music_slider.set_value_no_signal(music_volume)
	_sfx_slider.set_value_no_signal(sfx_volume)
	_music_value.text = "%d%%" % roundi(music_volume * 100.0)
	_sfx_value.text = "%d%%" % roundi(sfx_volume * 100.0)
	_vibration_toggle.set_pressed_no_signal(SDKManager.get_vibration_enabled())


func _refresh_platform_info() -> void:
	var lock_state: String = "LOCKED" if SDKManager.is_pause_locked() else "unlocked"
	_platform_info.text = "Platform: %s   |   Language: %s\nInterstitial: %s   |   Rewarded: %s   |   Leaderboards: %s\nAuthorized: %s   |   Best score: %d   |   Game tree: %s" % [
		SDKManager.get_platform_id(),
		SDKManager.get_platform_language(),
		str(SDKManager.is_interstitial_supported()),
		str(SDKManager.is_rewarded_supported()),
		SDKManager.get_leaderboards_type(),
		str(SDKManager.is_player_authorized()),
		SDKManager.get_best_score(),
		lock_state,
	]


# --------------------------------------------------------------
#  Тестовые тоны для проверки шин Music и SFX
# --------------------------------------------------------------

func _create_test_audio_players() -> void:
	_music_player = AudioStreamPlayer.new()
	_music_player.bus = &"Music"
	_music_player.stream = _make_test_tone(TEST_MUSIC_TONE_HZ)
	add_child(_music_player)
	_sfx_player = AudioStreamPlayer.new()
	_sfx_player.bus = &"SFX"
	_sfx_player.stream = _make_test_tone(TEST_SFX_TONE_HZ)
	add_child(_sfx_player)


func _make_test_tone(frequency: float) -> AudioStreamWAV:
	# Генерируем короткий синусоидальный тон (16 бит PCM) без внешних ассетов.
	var sample_rate: int = 44100
	var frames: int = int(sample_rate * TEST_TONE_DURATION_SEC)
	var fade_frames: int = maxi(int(sample_rate * TEST_TONE_FADE_SEC), 1)
	var data: PackedByteArray = PackedByteArray()
	data.resize(frames * 2)
	for i in range(frames):
		var envelope: float = minf(float(i) / float(fade_frames), minf(float(frames - 1 - i) / float(fade_frames), 1.0))
		var sample: int = int(round(sin(TAU * frequency * float(i) / float(sample_rate)) * TEST_TONE_AMPLITUDE * envelope))
		data.encode_s16(i * 2, sample)
	var stream: AudioStreamWAV = AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = sample_rate
	stream.stereo = false
	stream.data = data
	return stream


func _play_test_tone(player: AudioStreamPlayer) -> void:
	if player == null:
		return
	if player.playing:
		player.stop()
	player.play()
	_log("Test tone played on bus '%s'" % player.bus, COLOR_INFO)


# --------------------------------------------------------------
#  Экранный лог
# --------------------------------------------------------------

func _log(message: String, color: String = COLOR_INFO) -> void:
	var time: Dictionary = Time.get_time_dict_from_system()
	var stamp: String = "%02d:%02d:%02d" % [time.get("hour", 0), time.get("minute", 0), time.get("second", 0)]
	_log_label.append_text("[color=#%s][%s][/color] %s\n" % [color, stamp, message.xml_escape()])
	_log_line_count += 1
	if _log_line_count > LOG_MAX_LINES:
		_log_label.clear()
		_log_label.append_text("[color=#%s]--- log truncated ---[/color]\n" % COLOR_WARN)
		_log_line_count = LOG_TRUNCATED_LINES
