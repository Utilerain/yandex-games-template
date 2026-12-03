# Yandex Games Template (Godot 4.5.2 + Playgama Bridge)

Boilerplate-шаблон Godot **4.5.2 (GDScript, рендерер Compatibility)** с интеграцией
**Playgama Bridge** для публикации HTML5-сборок на **Яндекс Играх**: пауза/звук по
требованиям модерации, реклама (Interstitial/Rewarded), облачные сохранения с
локальным фолбэком, настройки игрока и лидерборды.

## Структура проекта

```
project.godot                          # конфигурация: autoload, main scene, gl_compatibility
default_bus_layout.tres                # шины: Master, Music, SFX
autoload/
  sdk_manager.gd                       # SDKManager — единая обёртка над Bridge
scenes/
  debug_sdk.tscn                       # отладочная сцена (main scene шаблона)
scripts/
  debug_sdk.gd                         # логика отладочной сцены
addons/playgama_bridge/                # плагин Playgama Bridge (v2.4.0)
  bridge.gd                            #   autoload Bridge (не трогаем)
  template/index.html                  #   Custom HTML Shell для Web-экспорта
  template/playgama-bridge.js          #   локальный фолбэк SDK (копируется в билд)
  template/playgama-bridge-config.json #   конфиг SDK (копируется в билд)
sample.tscn                            # пример-заготовка (можно удалить)
```

Порядок autoload: `Bridge` → `SDKManager`. Игровой код обращается только к
`SDKManager` (напрямую `Bridge` не трогаем).

## Быстрый старт

1. Откройте проект в Godot 4.5.2, запустите `scenes/debug_sdk.tscn` — в редакторе
   Bridge работает через editor-mock'и. Interstitial имитирует успешный показ,
   Rewarded имитирует показ с выдачей награды, лидерборды возвращают ошибку
   о недоступности, а сохранения пишутся в локальные файлы `user://*.save`.
2. Реальный SDK включается автоматически в HTML5-сборке.
3. Игровые сценарии:
   - загрузка сохранения: `SDKManager.load_game_data()`, данные приходят сигналом
     `save_loaded`, чтение — `SDKManager.get_game_data()` / `get_best_score()`;
   - сохранение: `SDKManager.save_game_data({...})` (словарь сливается в
     `game_data` и сразу пишется в локальный кэш). Пока Bridge сохраняет данные,
     следующий запрос ждёт завершения текущего. Если за это время игра сохраняется
     несколько раз, Bridge получает последнее полное состояние. Если запись в Bridge
     не завершилась успешно, при загрузке используется локальная копия, а следующая
     команда сохранения снова отправляет данные в Bridge;
   - настройки: `set_music_volume()`, `set_sfx_volume()`, `set_vibration_enabled()`,
     фиксация в сохранении — `save_settings()`;
   - реклама: `show_interstitial()` / `show_rewarded()`; исходы Rewarded — сигналы
     `ad_rewarded`, `ad_closed(rewarded: bool)`, `ad_error`;
   - лидерборды: `submit_score("main", score)`, `fetch_top_entries("main", 10, true)`,
     `fetch_player_rank("main")`;
   - готовность игры: `SDKManager.send_game_ready()` — вызывается, когда главный
     UI готов (в шаблоне — в `_ready()` отладочной сцены).

## Настройки Web-экспорта (Godot 4.5.2)

Файл `export_presets.cfg` уже настроен; основные пункты (Project → Export → Web):

| Настройка | Значение |
|---|---|
| Custom HTML Shell | `res://addons/playgama_bridge/template/index.html` |
| Variant → Thread Support | **Off** (однопоточный экспорт без SharedArrayBuffer — совместимость с iOS Safari/WebView и модерация Яндекса) |
| Variant → Extensions Support | Off (если нет GDExtension) |
| VRAM Texture Compression | For Desktop: On, For Mobile: On |
| Canvas Resize Policy | 2 (Adjust to page) |
| Progressive Web App | Off |
| Export Path | например `builds/web/index.html` |

Для экспорта из командной строки в PowerShell сначала создайте папку сборки:

```powershell
New-Item -ItemType Directory -Force builds/web | Out-Null
godot --headless --export-release Web
```

Дополнительно:

- Рендерер проекта — `gl_compatibility` (WebGL 2), `textures/vram_compression/import_etc2_astc=true`.
- Плагин Bridge при экспорте сам копирует `playgama-bridge.js` и
  `playgama-bridge-config.json` рядом с `index.html` (см. `postprocessor.gd`).
- В билд попадает только то, что включено в экспорт; сцена `debug_sdk.tscn`
  отладочная — при желании исключите её из финального билда и переключите
  `run/main_scene` на игровую сцену.
- Загрузка на хостинг: архив с файлами сборки в корне архива (index.html, .js,
  .pck, .wasm, playgama-bridge.js, playgama-bridge-config.json).
- Хостинг должен отдавать правильные MIME-типы и CORS-заголовки (Яндекс хостинг
  делает это автоматически).

### Аудио-шины

`default_bus_layout.tres`: `Master` (глушится трекером блокировки при рекламе/
потере фокуса), `Music` и `SFX` (громкость игрока, применяются через
`linear_to_db`, 0.0 → mute). В проекте добавляйте звуковые узлы на шины
`Music`/`SFX`, не на `Master`.

## Чек-лист перед отправкой на модерацию Яндекс Игр

- [ ] Игра запускается в HTML5-сборке (Chrome/Firefox/Safari/iOS WebView), без ошибок в консоли.
- [ ] `SDKManager.send_game_ready()` вызывается после загрузки UI (проверить лог).
- [ ] Локаль применена: `Bridge.platform.language` → `TranslationServer` (ru/en/...), тексты переведены.
- [ ] Interstitial: игра ставится на паузу и глушится во время показа, состояние восстанавливается после закрытия/ошибки.
- [ ] Rewarded: награда выдаётся строго по `ad_rewarded` / `ad_closed(true)`; закрытие без награды — без награды.
- [ ] Потеря фокуса/сворачивание вкладки: пауза + тишина, при возврате — восстановление (клик по вкладке).
- [ ] Сохранение: облако при авторизации, локальный кэш всегда; проверки неавторизованного игрока.
- [ ] Лидерборды: отправка лучшего счёта (`submit_score` не отправляет худший поверх лучшего);
      неавторизованный игрок → аккуратная ошибка без краша; пустая таблица/ошибка API → фолбэк-сообщения.
- [ ] `minimumDelayBetweenInterstitial` ≥ 60 c и между показами есть геймплей (требование Яндекса).
- [ ] Никаких внешних ссылок/рекламы вне SDK Яндекса; игра не вызывает сторонние платёжные системы.
- [ ] Неавторизованный игрок: игра полностью играбельна, функции с авторизацией — опциональны.
- [ ] Проверка ошибок API: всё оборачивается в безопасные вызовы (SDKManager уже делает это).
- [ ] В `playgama-bridge-config.json` указан корректный id лидерборда (техническое имя из консоли Яндекса).
- [ ] Иконка/скриншоты/описание в консоли Яндекса заполнены; возрастной рейтинг указан.
- [ ] Сборка собрана последним стабильным Godot 4.5.2, Thread Support выключен.

## Полезные сигналы SDKManager

`focus_changed`, `pause_lock_changed`, `interstitial_started`, `interstitial_closed`,
`ad_rewarded`, `ad_closed`, `ad_error`, `save_loaded`, `save_saved`,
`settings_changed`, `leaderboard_score_submitted`, `leaderboard_entries_loaded`,
`leaderboard_player_rank_loaded`.
