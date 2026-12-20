# Персональный OAuth-сервер HealthDay

Сервер нужен, потому что Huawei REST требует `client_secret`. Секрет приложения не встраивается в IPA. Сервер не предоставляет методов чтения медицинских данных и не запрашивает их у Huawei. Он получает код входа и токены; они проходят через память процесса. Короткоживущие коды входа и привязки сессии временно находятся в D1; истёкшие записи удаляются по расписанию. Резервные копии D1 могут сохранять такие записи дольше; используемые коды имеют короткий срок действия. Токены в БД не записываются.

**Ничего не развёрнуто автоматически.** Перед размещением владелец должен согласиться с обработкой кодов и токенов Cloudflare, проверить доступность сервиса из своей сети и оставить тарифы Workers/D1 **Free**. Можно адаптировать тот же контракт к собственному HTTPS-серверу.

## Развёртывание после подтверждения Huawei

1. Войти в свой аккаунт Cloudflare Free. Подключить Node/npm на Windows и официальный Wrangler CLI. Не подключать платные планы.
2. В каталоге `Broker` выполнить `npx wrangler login`, затем `npx wrangler d1 create healthday-oauth`.
3. В `wrangler.toml` заменить `database_id`, `BASE_URL`, `HUAWEI_CLIENT_ID`. В `HUAWEI_SCOPES` оставить только одобренные Huawei разрешения чтения. Для сна добавить `https://www.huawei.com/healthkit/sleep.read`, для тренировок — `https://www.huawei.com/healthkit/activityrecord.read`, если одобрены. Исторический доступ также может требовать отдельного scope из консоли.
4. Создать таблицу: `npx wrangler d1 execute healthday-oauth --remote --file=schema.sql`.
5. Сохранить секрет Huawei через `npx wrangler secret put HUAWEI_CLIENT_SECRET`. Значение вводится в защищённый интерактивный запрос, не в командную строку и не в GitHub.
6. Создать локально случайный ключ из 32 байт, например интерактивным Node: `require('node:crypto').randomBytes(32).toString('base64url')`. Сохранить его через `npx wrangler secret put PAIRING_KEY`; то же значение владелец вводит в настройках HealthDay на iPhone. Не отправлять ключ в чат.
7. В Huawei зарегистрировать точный redirect URI `https://ВАШ-АДРЕС/callback`. Не регистрировать чужой сервер или выдуманный домен.
8. Выполнить `npx wrangler deploy`, проверить `/config` с ключом через локальный скрипт, затем вход на iPhone. Не включать подробное логирование запросов/ответов и `wrangler tail` при реальной авторизации.

`HEALTH_RECORD_TYPES` — дополнительные точные типы healthRecords, разделённые пробелом. Сон добавляется приложением автоматически при наличии соответствующего scope; остальные record-типы обнаруживаются по доступным data collectors либо задаются здесь после проверки документации и разрешений. Не вводить sampling-типы вместо health record-типов.

## Контракт

- `GET /config` — `client_id`, `scopes`, `record_types`.
- `POST /session` — challenge S256 от iPhone и `app_state`; выдаёт короткоживущий URL запуска авторизации.
- `GET /authorize` — одноразовый переход на официальный сайт Huawei.
- `GET /callback` — проверка state Huawei, выдача одноразового ticket в `healthday://oauth` с исходным app_state.
- `POST /token` — ticket + verifier. Код атомарно удаляется из D1 и обменивается через Huawei.
- `POST /refresh` — обновление Huawei refresh token.

Все методы кроме двух браузерных маршрутов требуют `Authorization: Bearer PAIRING_KEY`. Клиент не может выбрать чужой redirect, дополнительные scopes или upstream URL. Отсутствует CORS для браузерных клиентов. Bearer и токены не помещаются в redirect URL. S256 используется между iPhone и этим сервером; это не утверждение о поддержке PKCE сервером Huawei.

Если Huawei не возвращает список granted scopes, приложение не выдумывает его: выполняет доступные sampling-запросы и пробует отдельные record-запросы из конфигурации. Ошибки разрешений фиксируются в отчёте. Хостинг имеет инфраструктурный доступ к памяти и сетевым метаданным: «свой аккаунт» не означает отсутствие стороннего оператора.

## Проверка

`node --test test/*.test.mjs` проверяет реальный SQL на SQLite in-memory, одноразовое потребление ticket при двух одновременных запросах, неверный verifier, истечение сессии, отказ пользователя, требование pairing, read-only scopes и обработку ошибки refresh. Это не заменяет тест на развёрнутом Cloudflare и Huawei.

[Workers Free](https://developers.cloudflare.com/workers/platform/pricing/) · [D1 Free](https://developers.cloudflare.com/d1/platform/pricing/) · [Huawei OAuth](https://developer.huawei.com/consumer/en/doc/HMSCore-Guides/auth-example-0000001054581058)
