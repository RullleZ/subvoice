# SubVoice

Приложение для распознавания и озвучки субтитров в реальном времени (macOS и iOS).

> **Примечание:** Этот проект создан при помощи искусственного интеллекта (Built with AI).

## Возможности iOS-версии
- Захват экрана других приложений через **ReplayKit Broadcast Upload Extension** (`SampleHandler`)
- Распознавание текста субтитров в реальном времени через Apple **Vision**
- Автономная оффлайн-озвучка через встроенный синтезатор Apple (`AVSpeechSynthesizer`)
- Опциональная облачная озвучка через **Gemini** с автоматическим откатом на системный голос

## Сборка `.ipa` для Sideloadly
Workflow `.github/workflows/build-ios-ipa.yml` автоматически собирает неподписанный `SubVoiceiOS-unsigned.ipa` на раннере `macos-latest` (раздел **Actions → Build SubVoice iOS (.ipa) → Artifacts**).
