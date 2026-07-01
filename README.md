# PTZ Viewer Mobile

Мобильная (Android) версия приложения для управления PTZ-камерами Hikvision по локальной сети. Полный аналог десктопного [PTZ Viewer](https://github.com/Ctfy21/ptz-viewer): поиск камер в подсети, авторизация, живое видео со субстрима и управление поворотом/наклоном/зумом/фокусом нажатием с удержанием.

## Возможности

- **Поиск камер** в локальной подсети `/24`: параллельные TCP-пробы порта 80 + отпечаток ISAPI (фильтрация ложных срабатываний —generic web-серверы с HTML не проходят).
- **Авторизация HTTP Digest** с реальной проверкой пароля: сначала пробуем `/ISAPI/System/deviceInfo` без авторизации, требуем `401`, затем отправляем учётные данные и принимаем только `200`. Любой пароль «не прокатит».
- **Кеширование учётных данных** по IP (`shared_preferences`): повторное подключение к известной камере без повторного ввода пароля.
- **Живое видео RTSP** субстрима канала `102` через `media_kit` (libmpv/FFmpeg) с low-latency-настройками (TCP-транспорт, без кеша).
- **PTZ-панель**: 8 направлений + кнопка «стоп», зум `+`/`−`, фокус «Ближе»/«Дальше» — управление жестом нажатия с удержанием (движение пока держишь, стоп по отпусканию).
- **Индикатор «Нет сигнала»** по состоянию плеера.

## Требования

- Android-телефон (arm64-v8a или armeabi-v7a) и Hikvision-камера, подключённые к **одной Wi-Fi-сети**.
- На телефоне разрешена установка APK из неизвестных источников.
- Камера: включён ISAPI (по умолчанию), открыт порт 80 (HTTP) и 554 (RTSP).

## Установка

1. Возьмите собранный APK:
   - `build/app/outputs/flutter-apk/app-release.apk` — release, **arm64-v8a** (~56 МБ, для современных телефонов);
   - `build/app/outputs/flutter-apk/app-debug.apk` — debug, универсальный (все ABI, ~187 МБ, для старых 32-битных телефонов или отладки).
2. Скопируйте APK на телефон (USB, мессенджер, облако).
3. Откройте файл на телефоне → разрешите установку из неизвестных источников → установите.
4. Запустите «PTZ Viewer».

## Использование

1. Откройте приложение — запустится поиск камер («Поиск камер…»).
2. Выберите камеру в выпадающем списке.
3. Введите логин (по умолчанию `admin`) и пароль. При неверном пароле показывается точная причина; при успехе креды сохраняются.
4. Появится живое видео со субстрима.
5. Управляйте PTZ, удерживая кнопки стрелок / зума / фокуса. Отпустите — движение остановится.
6. «Обновить» (↻) — пересканировать сеть.

## Сборка из исходников

```bash
flutter pub get
flutter run                # на подключённом телефоне (USB-отладка)
flutter build apk --release --target-platform=android-arm64   # release APK
```

Требуется Flutter 3.x + Android SDK (Android toolchain). Проверьте окружение: `flutter doctor`.

## Архитектура

```
lib/
  main.dart                    # точка входа, Material-тема, MediaKit.ensureInitialized()
  services/
    discovery.dart             # подсеть /24, NetworkInterface.list (без permission) + фолбэк network_info_plus
    hikvision.dart             # ISAPI-клиент: ручной HTTP Digest (MD5), checkAuth, PTZ, фокус, rtspUrl
    camera_store.dart          # кеш кредов (shared_preferences)
  ui/
    home_page.dart             # экран: поиск, выбор, видео (media_kit), статус, PTZ-панель
    credentials_dialog.dart    # диалог логина с проверкой пароля
    ptz_panel.dart             # PTZ/Zoom/Focus, press-and-hold
```

Сервисные модули не знают про Flutter; только `ui/*` и `main.dart` зависят от виджетов.

## Hikvision ISAPI — что используется

- Авторизация/инфо: `GET /ISAPI/System/deviceInfo` (HTTP Digest).
- PTZ (continuous): `PUT /ISAPI/PTZCtrl/channels/{ch}/continuous` с телом `<PTZData><pan/><tilt/><zoom/></PTZData>`. Стоп = все нули.
- Фокус: `PUT /ISAPI/System/Video/inputs/channels/{ch}/focus` с телом `<FocusData><focus/></FocusData>`. Стоп = `0`.
- Видео: `rtsp://{user}:{pass}@{host}:554/Streaming/Channels/{ch}{stream:02d}` (субстрим `stream=2` → `102`).

Скорости (как в десктопе): pan/tilt = 40, zoom = 20, focus = 40. Если на конкретной камере направление инвертировано — поправьте знаки в `lib/ui/ptz_panel.dart` (`_kDirections` для pan/tilt; привязки «Ближе»/«Дальше» для фокуса).

## Android-разрешения

`INTERNET`, `ACCESS_WIFI_STATE`, `ACCESS_NETWORK_STATE` + `usesCleartextTraffic="true"` (HTTP/RTSP без шифрования по локальной сети). Доступ к локальному IP берётся через `NetworkInterface.list` из `dart:io` — это **не требует** runtime-permission на локацию (в отличие от некоторых WiFi-плагинов).

## Отличия от десктопа

Функциональность идентична. Разница только в платформе и плеере: десктоп использует OpenCV/Pillow + Tkinter, мобильная версия — `media_kit` (libmpv) + Flutter/Material.
