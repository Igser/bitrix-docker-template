# Generium — Bitrix Docker Environment

Локальное окружение для разработки 1C-Bitrix на базе [bitrixdock](https://github.com/bitrixdock/bitrixdock). Запускается одной командой.

---

## Стек

| Сервис             | Образ                                  | Назначение                       | Порт                   |
| ------------------ | -------------------------------------- | -------------------------------- | ---------------------- |
| `php`              | `phpdockerio/php:8.3-fpm` + расширения | PHP-FPM 8.3 для Bitrix           | 9000 (внутренний)      |
| `web_server`       | `nginx:1.28`                           | Веб-сервер с конфигом для Bitrix | **80**, **443**        |
| `db`               | `percona/percona-server:8.4`           | База данных                      | **3306**               |
| `memcached`        | `memcached:latest`                     | Кэш Bitrix                       | внутренний             |
| `adminer`          | `dockette/adminer:full`                | Веб-интерфейс БД                 | **8080**               |
| `redis`            | `redis:latest`                         | Хранилище для push-сервера       | внутренний             |
| `push-server-pub`  | `ikarpovich/bitrix-push-server`        | Push-сервер (публикация)         | внутренний             |
| `push-server-sub`  | `ikarpovich/bitrix-push-server`        | Push-сервер (подписка)           | внутренний             |
| `workspace`        | `phpdockerio/php:8.3-cli` + node 24    | CLI-окружение (Composer, npm, git, zsh, @bitrix/cli) | tty |

---

## Требования

- **Docker Desktop** (Windows / macOS) или Docker Engine + Compose v2 (Linux)
- **Bash** — Git Bash на Windows, по умолчанию на Linux/macOS
- **Make** *(опционально)* — для удобных коротких команд. На Windows: `choco install make`

---

## Быстрый старт

### Вариант A: одна команда

```bash
make install
```

или без Make:

```bash
bash install.sh
```

Скрипт:

1. Проверит `docker` и `docker compose`
2. Создаст `.env` из `.env.example`
3. Сгенерирует случайный `PUSH_SECURITY_KEY`
4. Подготовит директории
5. Скачает `bitrixsetup.php` в `./www`
6. Соберёт образы и запустит стек

После запуска открой **http://localhost/** — попадёшь в установщик Bitrix.

### Вариант B: вручную

```bash
cp .env.example .env             # настрой при необходимости
docker compose build
docker compose up -d
curl -o www/bitrixsetup.php https://www.1c-bitrix.ru/download/scripts/bitrixsetup.php
```

---

## Установка Bitrix

1. Открой **http://localhost/bitrixsetup.php**
2. Введи лицензионный ключ или выбери демо-версию
3. На шаге настройки БД укажи:

   | Поле       | Значение         |
   | ---------- | ---------------- |
   | Сервер     | `db`             |
   | Пользователь | `bitrix` *(из .env)* |
   | Пароль     | `bitrix` *(из .env)* |
   | База данных | `bitrix` *(из .env)* |

4. После установки удали `bitrixsetup.php`.

---

## Команды

### Через Make

```
make install         # первичная установка (или top-up)
make up              # запустить
make down            # остановить + удалить контейнеры (БД сохраняется)
make restart         # перезапуск
make ps              # статус сервисов
make logs            # все логи
make logs-php        # только PHP
make logs-web        # только nginx
make logs-db         # только БД
make shell           # zsh внутри workspace (composer / npm / git)
make root-shell      # zsh внутри workspace под root
make php-shell       # bash внутри PHP-FPM
make db-shell        # mysql CLI
make download-bitrix # скачать bitrixsetup.php
make build           # пересобрать образы
make rebuild         # пересобрать без кэша
make clean           # остановить + удалить БД-volume
make nuke            # полностью обнулить (БД + www/* + логи)
make help            # список всех команд
```

### Без Make

| Действие | Команда |
| --- | --- |
| Запуск         | `docker compose up -d`                   |
| Остановка      | `docker compose down`                    |
| Логи           | `docker compose logs -f`                 |
| Workspace      | `docker compose exec -u www-data workspace zsh` |
| MySQL CLI      | `docker compose exec db mysql -ubitrix -pbitrix bitrix` |
| Пересборка     | `docker compose build --no-cache`        |

---

## Структура проекта

```
generium-webapp/
├── docker-compose.yml         # оркестрация сервисов
├── .env                       # переменные окружения (gitignored)
├── .env.example               # шаблон конфига
├── Makefile                   # автоматизация
├── install.sh                 # установщик
├── README.md                  # этот файл
│
├── www/                       # корень сайта (исходники Bitrix)
├── logs/
│   ├── php/                   # логи PHP-FPM
│   ├── nginx/                 # логи nginx
│   └── db/                    # логи MySQL
│
├── nginx/
│   ├── Dockerfile
│   └── conf/
│       ├── nginx.conf         # основной конфиг
│       ├── default.conf       # server-блок для Bitrix
│       └── upstream.conf      # FastCGI upstream
│
├── php/php83/
│   ├── Dockerfile             # PHP 8.3-FPM + расширения для Bitrix
│   └── php.ini                # настройки (память, opcache JIT)
│
├── percona/
│   ├── Dockerfile
│   ├── my.cnf                 # tuning под Bitrix
│   └── init/                  # SQL-скрипты для первого запуска БД
│
└── workspace/
    ├── Dockerfile             # PHP CLI + Node 24 + npm/yarn/pnpm + zsh
    └── php.ini
```

---

## Конфигурация

Все параметры — в `.env`. Основные:

| Переменная             | По умолчанию | Описание                                         |
| ---------------------- | ------------ | ------------------------------------------------ |
| `PHP_VERSION`          | `php83`      | Версия PHP-FPM (доступно: 56/71/73/74/80–85)     |
| `PHP_WORKSPACE_VERSION`| `8.3`        | Версия PHP CLI в workspace                       |
| `NODE_VERSION`         | `24.12.0`    | Версия Node.js в workspace                       |
| `WEB_SERVER_TYPE`      | `nginx`      | `nginx` или `apache`                             |
| `DB_SERVER_TYPE`       | `percona`    | `percona` или `mysql`                            |
| `MYSQL_VERSION`        | `8.4`        | `8.0` или `8.4`                                  |
| `INTERFACE`            | `0.0.0.0`    | `127.0.0.1` — только локально, `0.0.0.0` — LAN   |
| `SITE_PATH`            | `./www`      | Путь к корню сайта на хосте                      |
| `PUSH_SECURITY_KEY`    | *(random)*   | Ключ для push-сервера                            |

После изменения `.env` выполни `make restart` (или `docker compose up -d`).

---

## Доступы

| Что              | URL / параметры |
| ---------------- | --------------- |
| Сайт             | http://localhost/ или http://bitrix.local/ |
| Adminer          | http://localhost:8080 (Server: `db`) |
| MySQL извне      | `localhost:3306` (user `bitrix`, password `bitrix`) |

> Чтобы работал `bitrix.local`, добавь строку `127.0.0.1 bitrix.local` в hosts:
> - **Windows:** `C:\Windows\System32\drivers\etc\hosts` (от администратора)
> - **Linux/macOS:** `/etc/hosts`

---

## Workspace: дев-инструменты

В контейнере `workspace` уже установлены:

- **PHP 8.3 CLI** + расширения для Bitrix
- **Node.js 24.12.0** через nvm + **npm / yarn / pnpm / @bitrix/cli**
- **git, ssh, vim, nano, mc, zsh** (с oh-my-zsh + автосаджест)
- SSH-ключи смонтированы из `~/.ssh` (read-only)

```bash
make shell
# теперь внутри контейнера:
composer install
npm install
bitrix --help
```

---

## Troubleshooting

**`port is already allocated`** — занят порт 80, 443, 3306 или 8080.
Останови мешающий процесс или поменяй проброс в `docker-compose.yml`.

**`bind source path does not exist: ~/.ssh`** — нет SSH-папки.
Создай: `mkdir -p ~/.ssh`. install.sh делает это автоматически.

**Ошибки доступа к `logs/`** — права на смонтированных томах.
На Linux: `sudo chown -R 1000:1000 logs/`.

**Bitrix не видит memcached** — указывай хост `memcached`, порт `11211`.

**Push-сервер не работает** — проверь, что в Bitrix-настройках указан тот же `PUSH_SECURITY_KEY`, что и в `.env`. Сервисы публикации и подписки доступны по DNS-именам `push-server-pub:8010` и `push-server-sub:8010` изнутри docker-сети.

**Сменил `.env` — изменения не применились** — нужен `make restart` (контейнеры читают env только при создании).

**Хочу обнулить БД** — `make clean` (удалит только volume) или `make nuke` (обнулит всё).

---

## Заметки

- Стек оптимизирован для **разработки**, не для продакшена.
- `INTERFACE=0.0.0.0` делает БД и сайт доступными из локальной сети — для строго локальной работы поставь `127.0.0.1`.
- PHP-конфиг агрессивный по памяти: `memory_limit=2048M`, opcache 512MB, JIT включён.
- Для отладки через Xdebug нужно дополнительно установить расширение в `php/php83/Dockerfile` и отключить opcache JIT.
