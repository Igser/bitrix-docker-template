# Docker — Полный технический справочник

Глубокая документация по Docker-инфраструктуре проекта **generium-webapp** (Bitrix на базе [bitrixdock](https://github.com/bitrixdock/bitrixdock)).

> Для быстрого старта см. [README.md](./README.md). Этот документ — справочник по архитектуре, конфигурации и операциям.

---

## Оглавление

1. [Архитектура](#1-архитектура)
2. [Сервисы — детальный справочник](#2-сервисы--детальный-справочник)
3. [docker-compose.yml — разбор директив](#3-docker-composeyml--разбор-директив)
4. [Сеть](#4-сеть)
5. [Тома и персистентность](#5-тома-и-персистентность)
6. [Dockerfiles — что внутри образов](#6-dockerfiles--что-внутри-образов)
7. [Конфигурационные файлы](#7-конфигурационные-файлы)
8. [Переменные окружения](#8-переменные-окружения)
9. [Жизненный цикл контейнеров](#9-жизненный-цикл-контейнеров)
10. [Операции — типовые сценарии](#10-операции--типовые-сценарии)
11. [Кастомизация и расширение](#11-кастомизация-и-расширение)
12. [Производительность и тюнинг](#12-производительность-и-тюнинг)
13. [Безопасность](#13-безопасность)
14. [Backup и восстановление](#14-backup-и-восстановление)
15. [Логирование и отладка](#15-логирование-и-отладка)
16. [Обновление образов](#16-обновление-образов)
17. [Troubleshooting](#17-troubleshooting)
18. [Cheatsheet](#18-cheatsheet)

---

## 1. Архитектура

### Высокоуровневая схема

```
                ┌─────────────────────────────────────────────────────┐
                │                  HOST (Windows / Docker Desktop)    │
                │                                                     │
   Browser ─┬─► │ :80   :443  ─►  web_server (nginx)  172.18.0.9      │
            │   │                       │                             │
   curl ────┤   │                       │  fastcgi → php-upstream     │
            │   │                       ▼                             │
   Adminer ─┤   │ :8080 ─►  adminer ──► db                            │
   UI       │   │                       ▲                             │
            │   │                       │                             │
   MySQL ───┘   │ :3306 ─►  db (percona) :3306                        │
                │           │                                         │
                │           ▼                                         │
                │   ┌─────────────────────┐                           │
                │   │   Docker network    │                           │
                │   │   bitrixdock        │     ┌─────────────────┐   │
                │   │   172.18.0.0/24     │◄───►│ php (FPM :9000) │   │
                │   │                     │     └─────────────────┘   │
                │   │                     │     ┌─────────────────┐   │
                │   │                     │◄───►│ memcached :11211│   │
                │   │                     │     └─────────────────┘   │
                │   │                     │     ┌─────────────────┐   │
                │   │  push-server-pub    │◄───►│ redis :6379     │   │
                │   │  172.18.0.11 :8010  │     └─────────────────┘   │
                │   │                     │     ┌─────────────────┐   │
                │   │  push-server-sub    │◄───►│ workspace       │   │
                │   │  172.18.0.10 :8010  │     │ 172.18.0.12     │   │
                │   └─────────────────────┘     └─────────────────┘   │
                └─────────────────────────────────────────────────────┘

                              Bind-mounts (host → container):
                              ./www         → /var/www/bitrix   (php, web, workspace)
                              ./logs/php    → /var/log/php      (php)
                              ./logs/nginx  → /var/log/nginx    (web_server)
                              ./logs/db     → /var/log/mysql    (db)
                              ./percona/init → /docker-entrypoint-initdb.d (db, init only)
                              ~/.ssh        → /root/.ssh, /var/www/.ssh   (workspace)

                              Named volume:
                              db            → /var/lib/mysql    (db, persistent)
```

### Поток HTTP-запроса

1. Браузер → `http://localhost/page` → проброс порта `:80` host → `web_server`
2. nginx находит соответствие в `default.conf`, пробует `try_files`, при неуспехе → `@bitrix` location
3. nginx делает FastCGI-запрос на `php-upstream` (определён в `upstream.conf` как `php:9000`)
4. PHP-FPM в контейнере `php` исполняет `bitrix/urlrewrite.php` или конкретный `*.php`
5. PHP читает/пишет файлы в `/var/www/bitrix` (тот же bind-mount, что у nginx)
6. PHP при необходимости подключается к `db:3306`, `memcached:11211`
7. Push-функционал (чат, live feed) идёт через `push-server-pub:8010` и `push-server-sub:8010`, которые держат состояние в Redis

### Поток установки Bitrix

1. `bitrixsetup.php` (в `./www/`) запускается через nginx → PHP
2. Скачивает архив `bitrix_*.tar.gz` с серверов 1С-Bitrix в `/var/www/bitrix`
3. Распаковывается → появляется `index.php`, `bitrix/` и т.д.
4. Установщик через web-интерфейс прогоняет требования, создаёт таблицы в БД (`db`)
5. После установки `bitrixsetup.php` нужно удалить

---

## 2. Сервисы — детальный справочник

### `php` — PHP-FPM (основной runtime)

| Параметр | Значение |
| --- | --- |
| Образ | собирается из `./php/${PHP_VERSION}` (по умолчанию `php83`) |
| Базовый образ | `phpdockerio/php:8.3-fpm` |
| Внутренний порт | 9000 |
| Внешний порт | **не пробрасывается** (доступ только через nginx) |
| User в контейнере | `www-data` (UID 1000) |
| Рабочая директория | `/var/www/bitrix` |
| Пробуемые расширения | gd, imagick, intl, interbase, mbstring, mcrypt, memcache, memcached, mysql, opcache, soap, zip, dev |
| Tmpfs | `/tmp` (RAM, очищается при рестарте) |
| Security | `no-new-privileges:true` |
| Логи | `./logs/php/` (error.log, opcache.log) |
| Зависит от | — |

**Особенности:**
- `bitrix.local:172.18.0.9` в `extra_hosts` — нужен, чтобы код Bitrix, обращающийся сам к себе через cURL по доменному имени, попадал в nginx, а не блокировался
- `cron` отключён через `/etc/cron.deny` для www-data — Bitrix агент использует hit-based, не системный cron
- opcache JIT включён (`opcache.jit=1255`), buffer 100 MB

### `web_server` — Nginx

| Параметр | Значение |
| --- | --- |
| Образ | собирается из `./nginx/` |
| Базовый образ | `nginx:1.28` |
| Внутренние порты | 80, 443 |
| Внешние порты | `${INTERFACE}:80:80`, `${INTERFACE}:443:443` |
| IP в сети | 172.18.0.9 (фиксированный) |
| User | `www-data` (UID 1000 — синхронизирован с PHP) |
| Логи | `./logs/nginx/` (default-access/error.log, bitrix-access/error.log) |
| Зависит от | `php` (depends_on) |

**Особенности:**
- `extra_hosts` для `push-server-sub` и `push-server-pub` — фиксированные IP внутри сети bitrixdock, чтобы nginx мог их проксировать без DNS-задержек
- `links: php` — синхронизирует PHP-FPM сначала, обеспечивает старый-стиль discovery
- В `default.conf` `server_name` = `bitrix.local bitrix localhost` — сайт доступен по любому из этих имён

### `db` — Percona Server (MySQL-совместимый)

| Параметр | Значение |
| --- | --- |
| Образ | собирается из `./percona/` |
| Базовый образ | `percona/percona-server:8.4` (версия из `MYSQL_VERSION`) |
| Внутренний порт | 3306 |
| Внешний порт | `${INTERFACE}:3306:3306` |
| Том данных | named volume `db` → `/var/lib/mysql` |
| Init-скрипты | `./percona/init/*` → `/docker-entrypoint-initdb.d/` (выполняются один раз при пустом volume) |
| Логи | `./logs/db/` |

**Создаваемые объекты при первом запуске** (Docker entrypoint):
- БД `${MYSQL_DATABASE}` (default: `bitrix`)
- Пользователь `${MYSQL_USER}` с паролем `${MYSQL_PASSWORD}` и доступом ко всем таблицам в этой БД
- Root-пользователь с паролем `${MYSQL_ROOT_PASSWORD}`

**Тюнинг (см. `percona/my.cnf`):**
- `innodb_buffer_pool_size = 1G`
- `innodb_flush_log_at_trx_commit = 0` (быстрая запись, риск потери при рестарте — допустимо для dev)
- `transaction-isolation = READ-COMMITTED` (рекомендация Bitrix)
- `sql_mode=""` (Bitrix не любит strict mode)
- `skip-log-bin` (бинлог не нужен для одиночного dev-инстанса)

### `memcached`

| Параметр | Значение |
| --- | --- |
| Образ | `memcached:latest` |
| Внутренний порт | 11211 |
| Внешний порт | **не пробрасывается** |

В Bitrix-настройках укажи `memcached`, порт `11211`. PHP-расширения `php8.3-memcache` и `php8.3-memcached` уже установлены.

### `adminer`

| Параметр | Значение |
| --- | --- |
| Образ | `dockette/adminer:full` |
| Внешний порт | `${INTERFACE}:8080:80` |
| Upload limit | 1024 MB (для импорта дампов) |

URL: http://localhost:8080. Server: `db`, остальное из `.env`.

### `redis`

| Параметр | Значение |
| --- | --- |
| Образ | `redis:latest` |
| Внутренний порт | 6379 |
| Внешний порт | **не пробрасывается** |
| Назначение | хранилище для push-сервера |

### `push-server-pub` / `push-server-sub`

| Параметр | Значение |
| --- | --- |
| Образ | `ikarpovich/bitrix-push-server` |
| Внутренний порт | 8010 |
| IP | pub: 172.18.0.11, sub: 172.18.0.10 |
| Зависит от | `redis` |
| `MODE` | `pub` или `sub` соответственно |
| `SECURITY_KEY` | из `${PUSH_SECURITY_KEY}` |

Подключение из Bitrix-админки:
- Канал публикации: `http://push-server-pub:8010` (внутри сети) или через nginx-проксю `/bitrix/pub/`
- Канал подписки (WebSocket): через nginx `/bitrix/subws/` → `push-server-sub:8010`
- Тот же `SECURITY_KEY` обязательно нужно прописать в Bitrix → Настройки → Push-сервер

### `workspace` — dev-CLI контейнер

| Параметр | Значение |
| --- | --- |
| Образ | собирается из `./workspace/` с args `NODE_VERSION`, `PHP_WORKSPACE_VERSION` |
| Базовый образ | `phpdockerio/php:8.3-cli` |
| IP | 172.18.0.12 |
| User | `www-data` (UID 1000) — match с php |
| Окружение | PHP 8.3 CLI + Node 24 (через nvm) + npm, yarn, pnpm, @bitrix/cli + git, ssh, vim, nano, mc, zsh с oh-my-zsh |
| SSH-ключи | `~/.ssh` хоста смонтирован read-only в `/root/.ssh` и `/var/www/.ssh` |

Используется для:
- `composer install/update`
- `npm install`, фронтенд-сборка
- `git clone/pull/push` через SSH
- `bitrix-cli` команды
- Любые CLI-операции, требующие ту же версию PHP, что и production

---

## 3. docker-compose.yml — разбор директив

```yaml
services:
    php:
        build: ./php/${PHP_VERSION}
        # Контекст сборки и одновременно расположение Dockerfile.
        # Подмена через ${PHP_VERSION} даёт хот-свап версии PHP сменой одной строки в .env.

        volumes:
            - ${SITE_PATH}:/var/www/bitrix
            # Bind-mount: код сайта общий между php, web_server, workspace.
            # Изменения файлов на хосте мгновенно видны контейнерам.

            - ./logs/php:/var/log/php
            # Логи PHP-FPM наружу — открываются в IDE без exec в контейнер.

        environment:
            TZ: Europe/Moscow
            # Применяется к процессам в контейнере; см. также date.timezone в php.ini.

        networks:
            - bitrixdock
            # Подключение к пользовательской сети (см. ниже).

        restart: unless-stopped
        # Контейнер перезапускается при падении и при старте Docker daemon,
        # но не если был остановлен вручную.

        security_opt:
            - no-new-privileges:true
            # Запрет gain'а привилегий через setuid и т.п.

        tmpfs:
            - /tmp
            # /tmp — в RAM (быстрее, не пишется на диск, очищается при рестарте).

        extra_hosts:
            - "bitrix.local:172.18.0.9"
            # Маппинг внутри /etc/hosts контейнера.
            # Нужен, чтобы PHP-код, дёргающий http://bitrix.local/, попадал в nginx.

    web_server:
        build: ./${WEB_SERVER_TYPE}
        # nginx или apache в зависимости от .env.

        ports:
            - '${INTERFACE}:80:80'
            - '${INTERFACE}:443:443'
            # Формат: HOST_IP:HOST_PORT:CONTAINER_PORT.
            # 0.0.0.0 — все интерфейсы хоста; 127.0.0.1 — только localhost.

        networks:
            bitrixdock:
                ipv4_address: 172.18.0.9
                # Фиксированный IP — потому что extra_hosts в php-контейнере ссылается на него.

        links:
            - php
            # Legacy-механизм; обеспечивает порядок и DNS-имя `php`.

        depends_on:
            - php
            # Гарантирует, что php стартует первым.
            # NB: depends_on НЕ ждёт healthcheck, только сам факт запуска контейнера.

    db:
        build:
            context: ./${DB_SERVER_TYPE:-percona}
            args:
                MYSQL_VERSION: ${MYSQL_VERSION:-8.4}
            # Build-args передаются в ARG в Dockerfile (ARG MYSQL_VERSION=...).

        volumes:
            - ./${DB_SERVER_TYPE:-percona}/init:/docker-entrypoint-initdb.d
            # Все *.sql и *.sh из этой папки выполнятся при первой инициализации БД.
            # При повторных запусках (если volume `db` уже есть) — игнорируются.

            - db:/var/lib/mysql
            # Named volume: данные БД переживают `docker compose down`.
            # Удаляется только через `docker compose down -v`.

volumes:
    db:
        driver: local
        # Локальный том на хосте, управляется Docker'ом.
        # Полное имя: <COMPOSE_PROJECT_NAME>_db (например, generium_db).

networks:
    bitrixdock:
        ipam:
            config:
                - subnet: 172.18.0.0/24
                # Кастомная подсеть, чтобы фиксированные IP в extra_hosts работали стабильно.
```

---

## 4. Сеть

### Сеть `bitrixdock`

- Тип: bridge
- Subnet: **172.18.0.0/24** (256 адресов)
- DNS: автоматический Docker DNS — каждый сервис доступен по имени (`php`, `db`, `memcached`, `redis`)

### Фиксированные IP

| Сервис             | IP            | Зачем фиксированный |
| ------------------ | ------------- | ------------------- |
| `web_server`       | 172.18.0.9    | `extra_hosts` в `php` |
| `push-server-sub`  | 172.18.0.10   | `extra_hosts` в `web_server` |
| `push-server-pub`  | 172.18.0.11   | `extra_hosts` в `web_server` |
| `workspace`        | 172.18.0.12   | стабильность для VSCode-server |

Остальные сервисы получают IP динамически (172.18.0.2, .3, .4, ...).

### DNS внутри сети

Каждый сервис резолвится по имени:

```bash
# Изнутри workspace:
ping db                # → IP из 172.18.0.0/24
ping memcached
curl http://web_server # → 200
```

### Проброс портов наружу

| Хост-порт | Контейнер | Сервис | Управляется через |
| --- | --- | --- | --- |
| `${INTERFACE}:80` | nginx:80 | web_server | `INTERFACE` в .env |
| `${INTERFACE}:443` | nginx:443 | web_server | `INTERFACE` в .env |
| `${INTERFACE}:3306` | percona:3306 | db | `INTERFACE` в .env |
| `${INTERFACE}:8080` | adminer:80 | adminer | `INTERFACE` в .env |

Чтобы скрыть БД от LAN, поставь `INTERFACE=127.0.0.1`.

### Внутрисетевая адресация

Из контейнера в контейнер:
- `php:9000` — PHP-FPM
- `db:3306` — БД
- `memcached:11211` — memcached
- `redis:6379` — redis
- `push-server-pub:8010`, `push-server-sub:8010`

С хоста к контейнерам:
- `localhost:80`, `:443`, `:3306`, `:8080`

С контейнера к хосту:
- `host.docker.internal` (Docker Desktop) или специальный IP gateway

---

## 5. Тома и персистентность

### Bind-mounts

Тома, отображающие папки хоста в контейнер. Изменения с обеих сторон видны мгновенно.

| Хост | Контейнер | Сервисы | Назначение |
| --- | --- | --- | --- |
| `./www` | `/var/www/bitrix` | php, web_server, workspace | исходники Bitrix |
| `./logs/php` | `/var/log/php` | php | логи PHP-FPM |
| `./logs/nginx` | `/var/log/nginx` | web_server | логи nginx |
| `./logs/db` | `/var/log/mysql` | db | логи БД |
| `./percona/init` | `/docker-entrypoint-initdb.d` | db | init-скрипты (одноразово) |
| `~/.ssh` | `/var/www/.ssh`, `/root/.ssh` | workspace | SSH-ключи (read-only) |

### Named volumes

Управляются Docker, физически живут в `/var/lib/docker/volumes/` (Linux) или внутри WSL VM (Windows).

| Имя | Полное имя | Контейнер | Содержимое |
| --- | --- | --- | --- |
| `db` | `generium_db` | db | `/var/lib/mysql` — таблицы Percona |

### Что переживает что

| Действие | bind-mounts | named `db` |
| --- | --- | --- |
| `docker compose stop` | сохраняется | сохраняется |
| `docker compose down` | сохраняется | сохраняется |
| `docker compose down -v` | сохраняется | **удаляется** |
| `docker volume rm generium_db` | — | **удаляется** |
| `make nuke` | `www/*` и `logs/*/*.log` обнуляются | **удаляется** |

### Tmpfs

| Контейнер | Mount | Объём |
| --- | --- | --- |
| `php` | `/tmp` | в RAM, размером по умолчанию ~50% от RAM хоста |

---

## 6. Dockerfiles — что внутри образов

### `php/php83/Dockerfile`

```dockerfile
FROM phpdockerio/php:8.3-fpm
```

Базовый образ Ubuntu + PHP 8.3-FPM от phpdocker.io (хорошо поддерживается, регулярные обновления).

```dockerfile
RUN apt-get update && apt-get -y --no-install-recommends install \
    php8.3-dev php8.3-gd php8.3-imagick php8.3-intl php8.3-interbase \
    php8.3-mbstring php8.3-mcrypt php8.3-memcache php8.3-memcached \
    php8.3-mysql php8.3-opcache php8.3-soap php8.3-zip
```

Все расширения, которые требует Bitrix или активно использует.

| Расширение | Зачем |
| --- | --- |
| gd, imagick | работа с изображениями |
| intl | локализация |
| interbase | поддержка Firebird (для интеграций) |
| mbstring | обязательно для Bitrix (UTF-8 строки) |
| mcrypt | legacy-шифрование |
| memcache + memcached | кэш |
| mysql | основная БД |
| opcache | кэш bytecode |
| soap | веб-сервисы |
| zip | импорт/экспорт |
| dev | заголовки для возможной сборки расширений |

```dockerfile
COPY ./php.ini /etc/php/8.3/fpm/conf.d/90-php.ini
COPY ./php.ini /etc/php/8.3/cli/conf.d/90-php.ini
```

Один и тот же `php.ini` копируется и для FPM, и для CLI (на случай вызовов `php -f` внутри FPM-контейнера). Префикс `90-` — выше дефолтных, но ниже потенциальных override-конфигов.

```dockerfile
RUN usermod -u 1000 www-data
```

Меняет UID www-data на 1000 — соответствует UID типичного пользователя на Linux-хосте, что избавляет от проблем с правами на bind-mounted файлах. На Windows Docker Desktop нивелирует разницу UID транспарентно.

```dockerfile
RUN echo "www-data" > /etc/cron.deny && chmod 644 /etc/cron.deny
```

Запрещает www-data использовать системный cron — Bitrix использует hit-based агенты.

### `nginx/Dockerfile`

```dockerfile
FROM nginx:1.28

COPY conf/nginx.conf /etc/nginx/
COPY conf/default.conf /etc/nginx/conf.d/
COPY conf/upstream.conf /etc/nginx/conf.d/

RUN usermod -u 1000 www-data
```

Минимальный образ. UID 1000 для совпадения с PHP — неважен для самого nginx, но полезен на случай файловых операций.

### `percona/Dockerfile`

```dockerfile
ARG MYSQL_VERSION=8.4
FROM percona/percona-server:${MYSQL_VERSION}

COPY --chown=mysql:root --chmod=0664 my.cnf /etc/my.cnf.d/my.cnf
```

`ARG` принимается из `docker-compose.yml` (`args: MYSQL_VERSION`). Кладёт кастомный `my.cnf` с правильным владельцем и правами (Percona проверяет права на конфиги).

### `workspace/Dockerfile`

```dockerfile
ARG PHP_WORKSPACE_VERSION
FROM phpdockerio/php:$PHP_WORKSPACE_VERSION-cli
```

CLI-вариант того же образа PHP, но без FPM.

```dockerfile
RUN apt-get update && apt-get -y install \
    php$PHP_WORKSPACE_VERSION-mbstring php$PHP_WORKSPACE_VERSION-memcache \
    php$PHP_WORKSPACE_VERSION-mysql php$PHP_WORKSPACE_VERSION-tokenizer \
    php$PHP_WORKSPACE_VERSION-xml php$PHP_WORKSPACE_VERSION-zip \
    git iputils-ping mc nano ssh vim zsh
```

Минимально нужный набор для CLI-разработки (composer, git, IDE-helpers).

```dockerfile
RUN id ubuntu &>/dev/null && userdel -r ubuntu || true
RUN usermod -u 1000 www-data
```

В новых базовых образах появился пользователь `ubuntu` с UID 1000 — удаляем, чтобы UID www-data можно было менять без конфликта.

```dockerfile
USER www-data
ENV NVM_DIR /var/www/.nvm
RUN curl ...nvm... && nvm install ${NODE_VERSION}
ENV PATH $NVM_DIR/versions/node/v$NODE_VERSION/bin:$PATH
RUN npm install --global npm yarn pnpm@latest-10 @bitrix/cli
```

Node ставится через nvm (от www-data), потом PATH задаётся к конкретной версии, потом — глобальные пакеты.

```dockerfile
RUN sh -c "$(curl -L .../zsh-in-docker.sh)" -- \
    -t robbyrussell -p git \
    -p https://github.com/marlonrichert/zsh-autocomplete \
    -p https://github.com/zsh-users/zsh-autosuggestions \
    -p https://github.com/lukechilds/zsh-nvm
```

zsh с oh-my-zsh, тема robbyrussell, плагины: git, autocomplete, autosuggestions, nvm.

---

## 7. Конфигурационные файлы

### `php/php83/php.ini`

```ini
[php]
short_open_tag = On                    # Bitrix использует <? в шаблонах
display_errors = On                    # для dev — On; для prod — Off
error_log = "/var/log/php/error.log"
error_reporting = E_ALL ^ E_DEPRECATED ^ E_WARNING
log_errors = On
display_startup_errors = On
cgi.fix_pathinfo = 0                   # безопасность: не угадывать .php
date.timezone = "Europe/Moscow"
mbstring.internal_encoding = "UTF-8"
max_input_vars = 10000                 # Bitrix-админка отправляет много полей
post_max_size = 1024M
memory_limit = 2048M                   # Bitrix агрессивно потребляет память
upload_max_filesize = 1024M

[opcache]
opcache.jit = 1255                     # JIT mode: tracing, агрессивный
opcache.jit_buffer_size = 100M
opcache.revalidate_freq = 0            # для dev — проверять каждый раз
opcache.validate_timestamps = 1        # для dev — On; для prod — Off
opcache.max_accelerated_files = 100000 # Bitrix-кодовая база огромна
opcache.memory_consumption = 512
opcache.interned_strings_buffer = 64
opcache.fast_shutdown = 1
opcache.error_log = "/var/log/php/opcache.log"
```

**Ключевые точки для production:**
- `display_errors = Off`
- `opcache.validate_timestamps = 0` + `opcache.revalidate_freq` неважно
- `opcache.jit = disable` если есть конфликты со сторонними расширениями

### `percona/my.cnf`

```ini
[mysqld]
default-time-zone = "+03:00"           # Москва
sync_binlog = 0                        # бинлог отключён → быстрее запись
skip-log-bin
transaction-isolation = READ-COMMITTED # рекомендация Bitrix
tmp_table_size = 128M
max_heap_table_size = 128M
join_buffer_size = 8M
skip-name-resolve                      # без обратного DNS — быстрее коннекты
sql_mode=""                            # Bitrix не любит strict mode

innodb_flush_method = O_DIRECT         # обход OS-кэша — лучше при большом BP
innodb_buffer_pool_size = 1G           # подгоняй под RAM хоста
innodb_lock_wait_timeout = 50
innodb_log_buffer_size = 16M
innodb_flush_log_at_trx_commit = 0     # для prod = 1 (durability)
```

### `nginx/conf/nginx.conf`

Главный конфиг. Ключевое:
- `worker_processes auto` — по числу ядер
- `worker_connections 2048`
- `client_max_body_size 20m` — общий лимит загрузки (повышается на upload-локациях в default.conf)
- gzip включён для текстовых типов
- `merge_slashes off` — Bitrix-специфика, чтобы URL-обработка работала корректно
- `include /etc/nginx/conf.d/*.conf` подцепляет `default.conf` и `upstream.conf`

### `nginx/conf/default.conf` — server-блок Bitrix

```nginx
server {
    listen 80 deferred reuseport default;
    server_name bitrix.local bitrix localhost;
    root /var/www/bitrix;
    index index.php index.html bitrixsetup.php;
```

Слушает 80, `default` — отвечает на запросы без явного match по host.

```nginx
    location / {
        try_files $uri $uri/ @bitrix;
    }

    location @bitrix {
        fastcgi_pass php-upstream;
        ...
        fastcgi_param SCRIPT_FILENAME $document_root/bitrix/urlrewrite.php;
    }
```

Если файла нет — Bitrix-роутинг через `urlrewrite.php`.

```nginx
    location ~ ^/(restore.php|bitrix/admin/1c_exchange.php)$ {
        ...
        fastcgi_send_timeout 21600;     # 6 часов
        fastcgi_read_timeout 21600;
        client_body_buffer_size 1024m;
        client_max_body_size 1024m;
    }
```

Длинные операции импорта 1C и восстановления — увеличенные таймауты и body-size.

```nginx
    location ~ (/\.ht|/\.git|/composer|/bitrix/backup|/bitrix/updates|...) {
        deny all;
    }
```

Блок безопасности: запрет доступа к служебным директориям.

```nginx
    location /bitrix/pub/ {
        proxy_pass http://push-server-pub:8010;
    }
    location ~* ^/bitrix/subws/ {
        proxy_pass http://push-server-sub:8010;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $replace_upgrade;
        proxy_set_header Connection $connection_upgrade;
    }
```

Push-сервер: WebSocket для подписок, HTTP для публикации.

### `nginx/conf/upstream.conf`

```nginx
upstream php-upstream {
    server php:9000;
}
```

Здесь `php` — имя сервиса в docker-compose, резолвится через Docker DNS.

---

## 8. Переменные окружения

### Source of truth: `.env`

Compose читает `.env` из текущей директории. Все `${...}` в `docker-compose.yml` подставляются из неё.

### Полный список

| Переменная | Назначение | Где используется |
| --- | --- | --- |
| `COMPOSE_PROJECT_NAME` | префикс контейнеров и томов | Compose (имена `<prefix>_<service>_1`) |
| `PHP_VERSION` | подкаталог в `./php/` для сборки | `build: ./php/${PHP_VERSION}` |
| `PHP_WORKSPACE_VERSION` | версия PHP в workspace | build-arg → `FROM phpdockerio/php:$PHP_WORKSPACE_VERSION-cli` |
| `NODE_VERSION` | версия Node.js в workspace | build-arg → `nvm install` |
| `WEB_SERVER_TYPE` | nginx или apache | `build: ./${WEB_SERVER_TYPE}`, путь к логам |
| `DB_SERVER_TYPE` | percona или mysql | `build: ./${DB_SERVER_TYPE}` |
| `MYSQL_VERSION` | тег образа percona | build-arg → `FROM percona/percona-server:${MYSQL_VERSION}` |
| `MYSQL_DATABASE` | имя БД | env в db, начальная инициализация |
| `MYSQL_USER` | имя пользователя | env в db |
| `MYSQL_PASSWORD` | пароль пользователя | env в db |
| `MYSQL_ROOT_PASSWORD` | пароль root | env в db |
| `INTERFACE` | host IP для проброса портов | `ports: '${INTERFACE}:80:80'` |
| `SITE_PATH` | путь к коду на хосте | bind-mount |
| `PUSH_SECURITY_KEY` | секрет для push-сервера | env push-server-pub/sub |

### Внутренние environment в контейнерах

Помимо `.env`, прописаны прямо в `docker-compose.yml`:

```yaml
environment:
    TZ: Europe/Moscow                              # все сервисы
    REDIS_HOST: redis                              # push-server
    LISTEN_HOSTNAME: 0.0.0.0                       # push-server
    LISTEN_PORT: 8010                              # push-server
    MODE: pub | sub                                # push-server
    UPLOAD: 1024M                                  # adminer
```

### Применение изменений

После правки `.env`:

```bash
docker compose up -d   # пересоздаст контейнеры с новыми env
```

`docker compose restart` env НЕ перечитывает (берёт сохранённые в инстансе). После build-arg изменений (`PHP_VERSION`, `NODE_VERSION`, `MYSQL_VERSION`) нужен `docker compose build`.

---

## 9. Жизненный цикл контейнеров

### Порядок старта

1. `db` (depends_on отсутствует — стартует параллельно с другими)
2. `php` (без depends_on)
3. `redis` → `push-server-pub`, `push-server-sub` (depends_on: redis)
4. `web_server` (depends_on: php)
5. `memcached`, `adminer`, `workspace` — параллельно

`depends_on` гарантирует только порядок запуска контейнера, **не** готовность приложения внутри. PHP-FPM может ещё инициализироваться, когда nginx уже стартовал — но nginx в этом случае просто вернёт 502 на первый запрос.

### Restart-политика

```yaml
restart: unless-stopped
```

Контейнер автоматически перезапускается, если:
- упал процесс (exit != 0)
- перезагрузился Docker daemon
- перезагрузился host

НЕ перезапускается, если был остановлен через `docker compose stop` или `docker stop`.

### Healthchecks

В текущей конфигурации healthchecks **не определены**. Добавить можно так (пример для `db`):

```yaml
db:
    healthcheck:
        test: ["CMD", "mysqladmin", "ping", "-h", "localhost", "-uroot", "-p${MYSQL_ROOT_PASSWORD}"]
        interval: 10s
        timeout: 5s
        retries: 5
        start_period: 30s

web_server:
    depends_on:
        db:
            condition: service_healthy
        php:
            condition: service_started
```

С такой настройкой `web_server` дождётся реальной готовности БД.

### Stop / kill

```bash
docker compose stop          # SIGTERM, ждёт 10s, затем SIGKILL
docker compose stop -t 30    # таймаут 30s
docker compose kill          # сразу SIGKILL
```

---

## 10. Операции — типовые сценарии

### Старт с нуля

```bash
bash install.sh
```

Скрипт идемпотентен — повторный запуск ничего не сломает.

### Обычный рабочий день

```bash
docker compose up -d         # утром
# ... работаешь ...
docker compose stop          # вечером
```

Утром следующего дня `docker compose start` поднимет те же контейнеры с тем же состоянием.

### Перезагрузка после правки `.env`

```bash
docker compose up -d         # пересоздаст контейнеры
```

### Перезагрузка после правки nginx-конфига

```bash
docker compose restart web_server
# или горячая перезагрузка без рестарта:
docker compose exec web_server nginx -s reload
```

### После правки `php.ini`

```bash
docker compose restart php
```

Не нужно пересобирать — `php.ini` лежит в bind-mount? **Нет**, в текущей конфигурации `php.ini` копируется в образ через `COPY` в Dockerfile. Поэтому изменение в `./php/php83/php.ini` требует:

```bash
docker compose build php
docker compose up -d php
```

> Хочешь hot-reload `php.ini`? Добавь в `docker-compose.yml` сервису `php`:
> ```yaml
> volumes:
>     - ./php/php83/php.ini:/etc/php/8.3/fpm/conf.d/90-php.ini:ro
> ```

### После правки Dockerfile

```bash
docker compose build <service>
docker compose up -d <service>
```

или для всех:

```bash
docker compose build
docker compose up -d
```

### Чистая пересборка (сбросить кэш слоёв)

```bash
docker compose build --no-cache --pull
```

`--pull` дополнительно тянет свежий базовый образ.

### Получить shell в контейнере

```bash
docker compose exec workspace zsh                     # workspace, www-data
docker compose exec -u root workspace zsh             # workspace, root
docker compose exec php bash                          # php
docker compose exec db bash                           # db (Percona = OL Linux)
docker compose exec web_server bash                   # nginx
```

### Запустить разовую команду

```bash
docker compose exec -u www-data workspace composer install
docker compose exec -u www-data workspace npm run build
docker compose exec db mysql -ubitrix -pbitrix bitrix -e "SHOW TABLES;"
```

### Скопировать файл в/из контейнера

```bash
docker compose cp ./dump.sql db:/tmp/dump.sql
docker compose cp web_server:/var/log/nginx/error.log ./
```

### Полный сброс БД

```bash
docker compose down -v       # удалит volume db
docker compose up -d         # БД создастся заново из MYSQL_DATABASE/USER/PASSWORD
```

### Полный сброс всего

```bash
make nuke                    # БД + www/* + логи
# или вручную:
docker compose down -v
rm -rf www/* logs/*/*.log
```

---

## 11. Кастомизация и расширение

### Сменить версию PHP

```bash
# 1. В .env:
PHP_VERSION=php82
PHP_WORKSPACE_VERSION=8.2

# 2. Убедиться, что папка php/php82 существует.
#    Если нет — скопировать с https://github.com/bitrixdock/bitrixdock/tree/master/php/php82

# 3. Пересобрать:
docker compose build php workspace
docker compose up -d
```

### Сменить веб-сервер на Apache

```bash
# 1. В .env:
WEB_SERVER_TYPE=apache

# 2. Скопировать папку apache/ из bitrixdock в проект.

# 3. Пересобрать:
docker compose build web_server
docker compose up -d
```

### Сменить БД на MySQL вместо Percona

```bash
# 1. В .env:
DB_SERVER_TYPE=mysql

# 2. Скопировать папку mysql/ из bitrixdock в проект.

# 3. Пересоздать (волим чистую БД):
docker compose down -v
docker compose up -d
```

### Добавить Xdebug

В `php/php83/Dockerfile`:

```dockerfile
RUN apt-get update && apt-get -y install php8.3-xdebug
COPY ./xdebug.ini /etc/php/8.3/fpm/conf.d/95-xdebug.ini
```

Создать `php/php83/xdebug.ini`:

```ini
zend_extension=xdebug
xdebug.mode=develop,debug
xdebug.start_with_request=trigger
xdebug.client_host=host.docker.internal
xdebug.client_port=9003
xdebug.idekey=PHPSTORM
```

При включённом Xdebug **отключи JIT** в `php.ini`:

```ini
opcache.jit = disable
```

Пересобрать:

```bash
docker compose build php
docker compose up -d php
```

### Добавить ещё один сайт (multi-site)

Создать `nginx/conf/site2.conf` с другим `server_name` и `root`. Файл автоматически подхватится, т.к. `nginx.conf` включает `/etc/nginx/conf.d/*.conf`. Затем:

```bash
docker compose build web_server
docker compose up -d web_server
```

### Подключить SSL

1. Положить сертификаты в `nginx/conf/ssl/cert.pem` и `nginx/conf/ssl/key.pem`
2. Обновить `nginx/Dockerfile`: `COPY conf/ssl /etc/nginx/ssl`
3. В `default.conf` добавить:

```nginx
server {
    listen 443 ssl;
    server_name bitrix.local;
    ssl_certificate /etc/nginx/ssl/cert.pem;
    ssl_certificate_key /etc/nginx/ssl/key.pem;
    # ... остальное как в http server
}
```

### Изменить ресурсы контейнера

```yaml
php:
    deploy:
        resources:
            limits:
                cpus: '2.0'
                memory: 4G
            reservations:
                memory: 1G
```

Применяется только при `docker compose up` (перезапуск контейнера).

---

## 12. Производительность и тюнинг

### opcache (PHP)

| Параметр | Текущее | Рекомендация |
| --- | --- | --- |
| `opcache.memory_consumption` | 512 MB | для большого Bitrix-проекта — 1024 MB |
| `opcache.max_accelerated_files` | 100000 | под Bitrix хватает; считай: `find /var/www/bitrix -name '*.php' \| wc -l` |
| `opcache.validate_timestamps` | 1 | dev=1, prod=0 (**+30-50% к скорости**) |
| `opcache.revalidate_freq` | 0 | dev=0 (всегда проверять), prod игнорируется при `validate_timestamps=0` |
| `opcache.jit` | 1255 | для Bitrix даёт ~5-10% прироста; отключи при Xdebug |

### MySQL

| Параметр | Текущее | Рекомендация |
| --- | --- | --- |
| `innodb_buffer_pool_size` | 1G | 50-70% от RAM, посвящённой Docker'у |
| `innodb_flush_log_at_trx_commit` | 0 | dev=0 (быстрее), prod=1 (durability) |
| `query_cache_*` | (нет) | в MySQL 8 query cache удалён |

### nginx

| Параметр | Текущее | Заметки |
| --- | --- | --- |
| `worker_processes` | auto | по числу ядер хоста |
| `worker_connections` | 2048 | хватает на dev |
| `client_max_body_size` | 20m (общий) / 1024m (upload) | Bitrix-импорт может качать большие файлы |
| `gzip_comp_level` | 6 | sweet spot |

### Docker Desktop (Windows)

В Docker Desktop → Settings → Resources:
- **CPU**: минимум 4
- **Memory**: минимум 8 GB (для комфортной работы Bitrix)
- **Swap**: 2 GB
- **Disk image size**: 64+ GB (Bitrix файлы + БД растут)

### Производительность bind-mount на Windows

Windows + Docker Desktop передаёт файлы через виртуализацию (WSL2). Это **значительно медленнее** нативного диска. Для Bitrix:

- Открыть Docker Desktop → Settings → Resources → File Sharing
- Использовать `WSL2 backend` (а не Hyper-V)
- Размещать проект в WSL-папке (`\\wsl$\Ubuntu\home\user\projects\generium-webapp`) — даст 5-10x ускорение I/O

Альтернатива: использовать named volume для `www/` вместо bind-mount.

---

## 13. Безопасность

### Текущие меры

- `security_opt: no-new-privileges:true` для PHP
- `INTERFACE=0.0.0.0` (для prod) → `127.0.0.1`
- nginx: блокировка служебных директорий (`/.git`, `/.ht*`, `/bitrix/backup`, ...)
- nginx: `add_header X-Content-Type-Options nosniff`
- `cgi.fix_pathinfo=0` в php.ini
- cron запрещён для www-data

### Что не настроено (для production)

- Пароли БД дефолтные — **обязательно поменять** для prod
- HTTPS — нет сертификатов
- SELinux/AppArmor — не настроены
- `read_only: true` на контейнерах — не настроен
- secrets — пароли в `.env` plaintext (для dev OK)
- Limits на CPU/RAM — не выставлены

### Hardening для production

Перед выкаткой в prod:

```yaml
services:
    php:
        read_only: true
        tmpfs:
            - /tmp
            - /var/run
        cap_drop:
            - ALL
        cap_add:
            - CHOWN
            - SETUID
            - SETGID

    db:
        secrets:
            - mysql_root_password
            - mysql_password
        environment:
            MYSQL_ROOT_PASSWORD_FILE: /run/secrets/mysql_root_password
            MYSQL_PASSWORD_FILE: /run/secrets/mysql_password

secrets:
    mysql_root_password:
        file: ./secrets/mysql_root_password.txt
    mysql_password:
        file: ./secrets/mysql_password.txt
```

---

## 14. Backup и восстановление

### Дамп БД

```bash
docker compose exec db mysqldump \
    -uroot -p${MYSQL_ROOT_PASSWORD} \
    --single-transaction --quick --lock-tables=false \
    bitrix > backups/bitrix-$(date +%Y%m%d-%H%M).sql
```

Через make-таргет (можно добавить в Makefile):

```makefile
backup:
    @mkdir -p backups
    docker compose exec -T db mysqldump -uroot -p$(MYSQL_ROOT_PASSWORD) \
        --single-transaction --quick --lock-tables=false bitrix \
        | gzip > backups/bitrix-$$(date +%Y%m%d-%H%M).sql.gz
```

### Восстановление БД

```bash
docker compose exec -T db mysql -uroot -p${MYSQL_ROOT_PASSWORD} bitrix < backup.sql
# или из gzip:
gunzip -c backup.sql.gz | docker compose exec -T db mysql -uroot -p${MYSQL_ROOT_PASSWORD} bitrix
```

### Бэкап файлов

```bash
tar czf backups/www-$(date +%Y%m%d).tar.gz www/
```

### Бэкап named volume `db` (целиком)

```bash
docker run --rm -v generium_db:/data -v $(pwd)/backups:/backup alpine \
    tar czf /backup/db-volume-$(date +%Y%m%d).tar.gz -C /data .
```

### Восстановление named volume

```bash
docker compose down -v          # удалит старый volume
docker volume create generium_db
docker run --rm -v generium_db:/data -v $(pwd)/backups:/backup alpine \
    tar xzf /backup/db-volume-YYYYMMDD.tar.gz -C /data
docker compose up -d
```

---

## 15. Логирование и отладка

### Где какие логи

| Лог | Путь на хосте | Внутри контейнера |
| --- | --- | --- |
| PHP-FPM error | `./logs/php/error.log` | `/var/log/php/error.log` |
| PHP opcache | `./logs/php/opcache.log` | `/var/log/php/opcache.log` |
| nginx access | `./logs/nginx/default-access.log`, `bitrix-access.log` | `/var/log/nginx/...` |
| nginx error | `./logs/nginx/default-error.log`, `bitrix-error.log` | `/var/log/nginx/...` |
| MySQL | `./logs/db/` | `/var/log/mysql/` |

### Docker-логи (stdout/stderr контейнеров)

```bash
docker compose logs                     # все
docker compose logs -f                  # follow
docker compose logs --tail=100 php
docker compose logs --since=10m web_server
docker compose logs -t db               # с timestamp
```

### Внутри контейнера

```bash
docker compose exec php tail -f /var/log/php/error.log
docker compose exec web_server tail -f /var/log/nginx/bitrix-error.log
```

### Bitrix-логи

Bitrix пишет свои логи в `www/bitrix/php_interface/dbconn.log` (медленные запросы) и панели администратора → Настройки → Производительность → Журнал событий.

### Process inspection

```bash
docker compose top                      # все процессы во всех контейнерах
docker compose top php
docker stats                            # CPU/RAM в реальном времени
docker compose exec php ps aux
docker compose exec db netstat -tlnp    # открытые порты внутри контейнера
```

### Сетевая диагностика

```bash
# Проверить, что php видит db:
docker compose exec php ping -c 3 db

# Проверить FPM:
docker compose exec web_server curl -s -m 5 php:9000 || echo "FPM реагирует на TCP"

# Проверить DNS внутри сети:
docker compose exec workspace nslookup db
docker compose exec workspace nslookup memcached
```

---

## 16. Обновление образов

### Обновить базовые образы (latest)

```bash
docker compose pull              # тянет свежие версии всех `image:` сервисов
docker compose build --pull      # для сервисов, собираемых из Dockerfile, тянет свежий FROM
docker compose up -d
```

### Обновить только один сервис

```bash
docker compose pull memcached
docker compose up -d memcached
```

### Очистить мусор

```bash
docker image prune -a            # удалит висящие образы
docker volume prune              # удалит неиспользуемые volume (ОСТОРОЖНО)
docker system prune -a           # всё разом
docker builder prune             # кэш сборки
```

### Версии — текущие baseline'ы

| Образ | Версия | Источник |
| --- | --- | --- |
| `phpdockerio/php:8.3-fpm` | latest 8.3-fpm | Docker Hub |
| `phpdockerio/php:8.3-cli` | latest 8.3-cli | Docker Hub |
| `nginx:1.28` | pinned | Docker Hub |
| `percona/percona-server:8.4` | pinned (через MYSQL_VERSION) | Docker Hub |
| `memcached:latest` | rolling | Docker Hub |
| `redis:latest` | rolling | Docker Hub |
| `dockette/adminer:full` | rolling | Docker Hub |
| `ikarpovich/bitrix-push-server` | rolling | Docker Hub |

---

## 17. Troubleshooting

### `port is already allocated`

Какой-то процесс на хосте уже слушает 80 / 443 / 3306 / 8080.

```bash
# Windows:
netstat -ano | findstr :80
# Linux/Mac:
sudo lsof -i :80

# Решение 1: остановить процесс.
# Решение 2: сменить хост-порт в docker-compose.yml:
#   ports: - '${INTERFACE}:8081:80'
```

### `bind source path does not exist: ~/.ssh`

```bash
mkdir -p ~/.ssh
chmod 700 ~/.ssh
docker compose up -d workspace
```

### Bitrix показывает "ошибка соединения с БД"

```bash
# Проверь, что db поднят:
docker compose ps db
# Должен быть Up.

# Проверь параметры в bitrix/.settings.php — host должен быть "db", не "localhost"

# Проверь подключение из php-контейнера:
docker compose exec php php -r "var_dump(mysqli_connect('db', 'bitrix', 'bitrix', 'bitrix'));"
```

### nginx 502 Bad Gateway

```bash
# php-fpm лежит:
docker compose ps php
docker compose logs php

# php-fpm не отвечает на :9000:
docker compose exec web_server curl -v php:9000 || echo "проверь FPM"

# Решение: рестарт PHP
docker compose restart php
```

### nginx 504 Gateway Timeout

PHP не успевает выполниться. Увеличь:

```nginx
fastcgi_send_timeout 21600;
fastcgi_read_timeout 21600;
```

(Уже выставлено для админки и 1C — добавь в нужный location.)

### Bitrix медленный после первого запроса

opcache ещё не прогрет. Прогрев:

```bash
docker compose exec workspace bash -c "find /var/www/bitrix -name '*.php' | head -1000 | xargs -I {} php -l {} > /dev/null"
```

Или просто прокликай ключевые страницы.

### Permission denied на www/ или logs/

UID не совпадает. На Linux:

```bash
sudo chown -R 1000:1000 www logs
```

На Windows Docker Desktop эта проблема обычно отсутствует.

### `Cannot start service workspace: ssh: ...`

Проверь, что `~/.ssh` существует (см. выше). Если SSH-ключи не нужны — удали соответствующие volumes из `docker-compose.yml`:

```yaml
workspace:
    volumes:
        - ${SITE_PATH}:/var/www/bitrix
        # (закомментировать или удалить ~/.ssh строки)
```

### Push-сервер не работает

Чеклист:
1. `docker compose ps push-server-pub push-server-sub redis` — все должны быть Up
2. В Bitrix: Настройки → Push-сервер → ключ безопасности должен совпадать с `PUSH_SECURITY_KEY` из `.env`
3. WebSocket-проверка: `wscat -c ws://localhost/bitrix/subws/?CHANNEL_ID=test`

### Большой `docker.raw` / WSL2 disk

```bash
# Очистка:
docker system prune -a --volumes
# В Docker Desktop → Settings → Resources → Disk image size — можно уменьшить
```

### Docker Desktop падает на Windows

Settings → Resources → WSL Integration → отключить ненужные дистрибутивы. Перезапустить Docker Desktop.

---

## 18. Cheatsheet

```bash
# === Жизненный цикл ===
bash install.sh                                          # первичная установка
docker compose up -d                                     # старт
docker compose down                                      # стоп + удалить контейнеры (БД сохр.)
docker compose down -v                                   # + удалить БД-volume
docker compose stop                                      # пауза
docker compose start                                     # продолжить
docker compose restart                                   # перезапуск
docker compose ps                                        # статус

# === Сборка ===
docker compose build                                     # с кэшем
docker compose build --no-cache --pull                   # с нуля
docker compose build php                                 # только один сервис

# === Логи ===
docker compose logs -f                                   # все, follow
docker compose logs --tail=100 php
docker compose logs --since=10m

# === Shell ===
docker compose exec -u www-data workspace zsh
docker compose exec php bash
docker compose exec db mysql -uroot -p

# === Команды разово ===
docker compose exec -u www-data workspace composer install
docker compose exec -u www-data workspace npm run build
docker compose exec db mysqldump -uroot -p${MYSQL_ROOT_PASSWORD} bitrix > dump.sql

# === Тома ===
docker volume ls
docker volume inspect generium_db
docker volume rm generium_db

# === Сеть ===
docker network ls
docker network inspect generium_bitrixdock
docker compose exec workspace ping db

# === Чистка ===
docker image prune -a
docker volume prune
docker system prune -a --volumes

# === Make (если установлен) ===
make help                                                # все команды
make install up down restart logs shell db-shell clean nuke
```

---

> Документ синхронизирован с конфигурацией проекта по состоянию на 2026-04-29.
> Источник: [bitrixdock](https://github.com/bitrixdock/bitrixdock) (адаптировано).
