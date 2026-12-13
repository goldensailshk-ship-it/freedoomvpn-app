# Заглушка API FreedoomVPN

Временный сервер API для разработки приложения, пока нет бэкенда. Только стандартная библиотека Python 3.11+, без установки пакетов.

- Эндпоинты `/api/v1/...` из раздела 5 ТЗ и записок от 12–13.12.2026: `/app/config`, `/app/trial`, `/app/link`, `/app/subscription-config`, `/app/heartbeat`, `/app/probe-report`, `/app/version`, `/auth/telegram/start`, `/auth/telegram/status`, `/auth/access-code`, `/auth/email/request`, `/auth/email/verify`, `/auth/refresh`, `/auth/logout`, `/subscription`, `/notifications`, `/notifications/read`, а также `/speedtest/204` и `/speedtest/file?size=`.
- Конфигурации и список адресов подписаны **тестовым** ключом Ed25519 (`signing.py`, ключ публичный). Приложение принимает этот ключ только в сборке с `--dart-define=FREEDOOM_MOCK_API=true`; в релизных сборках его нет.
- Тестовые значения: код из письма `123456`, код члена семьи `FAMILY-0001`, email, начинающийся с `unbound`, считается не привязанным.
- Управление сценариями (только у заглушки): `POST /mock/telegram/confirm` с `{"login_id": "...", "result": "extended" | "used" | "one_device", "days": 4}`, `POST /mock/telegram/deny`, `POST /mock/state` с `{"sub_status": "paused"}` и др.

Запуск: `python3 tools/mock_api/server.py --port 8080`. Самопроверка: `python3 tests/check_app.py`.

`make_fixtures.py` пересоздаёт подписанные файлы для тестов Dart в `test/fixtures/freedoom/`.
