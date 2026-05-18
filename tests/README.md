# AmneziaWG OpenWrt Package E2E Tests

Docker-based end-to-end tests for the AmneziaWG packages, the LuCI protocol and
a real AmneziaWG VPN tunnel. They build the packages with the shared
`openwrt-package-ci` builder, run official OpenWrt x86_64 images in Docker and
check the installed packages, the netifd protocol handler, the real LuCI web
interface and two OpenWrt VMs connected through an AmneziaWG tunnel.

Docker-тесты пакетов AmneziaWG, LuCI-протокола и настоящего VPN-туннеля.
Собирают пакеты общим сборщиком `openwrt-package-ci`, запускают официальные
x86_64-образы OpenWrt в Docker и проверяют установленные пакеты, обработчик
netifd, настоящий веб-интерфейс LuCI и две OpenWrt VM, соединённые туннелем
AmneziaWG.

## Описание

Интеграционные тесты разделены на три сценария. Отдельно есть локальные проверки генератора и фикстур VPN, не требующие Docker:

- `tests/offline.sh` - общий локальный/CI запуск быстрых регрессионных тестов;
- `tests/watchdog-tests.sh` - детерминированная проверка полного цикла
  watchdog (DNS, handshake, диапазоны keepalive, повторные попытки, маршруты,
  peer-фильтрация и интервалы);
- `tests/tools-shell-tests.sh` - изолированная проверка uci-defaults и
  host-route helper, включая идемпотентность миграции cron;
- `tests/run.sh` - пакетный E2E: сборка `kmod-amneziawg`, `amneziawg-tools` и
  `luci-proto-amneziawg`, установка в OpenWrt rootfs только `kmod-amneziawg`
  и `amneziawg-tools`, проверка файлов,
  `awg genkey/pubkey/genpsk` и пробрасываемых AWG-опций установленного
  `/lib/netifd/proto/amneziawg.uc` в OpenWrt SNAPSHOT, его setup, renew,
  teardown, ошибки syncconf и запуск/остановку watchdog через mock ubus;
  затем тот же watchdog suite запускается на установленном APK под ash;
- `tests/luci/run.sh` - LuCI E2E: OpenWrt с `procd`, `ubus`, `rpcd` и
  `uhttpd`, отдельный контейнер Playwright/Chromium, проверка формы
  AmneziaWG (валидаторы и сохранение в UCI через rpcd);
- `tests/vpn/run.sh` - VPN E2E: **два Docker-контейнера**, в каждом запущена
  своя OpenWrt VM (по умолчанию SNAPSHOT; QEMU/KVM или TCG) с установленными `kmod-amneziawg` и
  `amneziawg-tools`; VM поднимают AmneziaWG-интерфейс через netifd/UCI и
  обмениваются ICMP через настоящий туннель; дополнительно с настоящим
  procd/dnsmasq проверяются обновление endpoint по DNS, восстановление
  трафика и удаление watchdog при ifdown.

В пакетном тесте ядро хоста не совпадает с ядром OpenWrt, поэтому
`kmod-amneziawg` там не загружается: проверяются установка пакета, файлы
модуля и проброс AWG-опций службой. В VPN-тесте у каждой VM своё ядро OpenWrt
6.12.122, поэтому там модуль загружается и туннель работает по-настоящему.

## Содержание

- [Разработка и проверка изменений](#%D1%80%D0%B0%D0%B7%D1%80%D0%B0%D0%B1%D0%BE%D1%82%D0%BA%D0%B0-%D0%B8-%D0%BF%D1%80%D0%BE%D0%B2%D0%B5%D1%80%D0%BA%D0%B0-%D0%B8%D0%B7%D0%BC%D0%B5%D0%BD%D0%B5%D0%BD%D0%B8%D0%B9)
- [Требования](#%D1%82%D1%80%D0%B5%D0%B1%D0%BE%D0%B2%D0%B0%D0%BD%D0%B8%D1%8F)
- [Быстрый старт](#%D0%B1%D1%8B%D1%81%D1%82%D1%80%D1%8B%D0%B9-%D1%81%D1%82%D0%B0%D1%80%D1%82)
- [Переменные окружения](#%D0%BF%D0%B5%D1%80%D0%B5%D0%BC%D0%B5%D0%BD%D0%BD%D1%8B%D0%B5-%D0%BE%D0%BA%D1%80%D1%83%D0%B6%D0%B5%D0%BD%D0%B8%D1%8F)
- [Архитектура и реализация](#%D0%B0%D1%80%D1%85%D0%B8%D1%82%D0%B5%D0%BA%D1%82%D1%83%D1%80%D0%B0-%D0%B8-%D1%80%D0%B5%D0%B0%D0%BB%D0%B8%D0%B7%D0%B0%D1%86%D0%B8%D1%8F)
- [Тестирование](#%D1%82%D0%B5%D1%81%D1%82%D0%B8%D1%80%D0%BE%D0%B2%D0%B0%D0%BD%D0%B8%D0%B5)
- [Диагностика](#%D0%B4%D0%B8%D0%B0%D0%B3%D0%BD%D0%BE%D1%81%D1%82%D0%B8%D0%BA%D0%B0)
- [Лицензия](#%D0%BB%D0%B8%D1%86%D0%B5%D0%BD%D0%B7%D0%B8%D1%8F)

## Разработка и проверка изменений

**Основные точки изменения:**

- `tests/run.sh` - пакетный E2E: версия OpenWrt, сборка APK, вызов runtime;
- `tests/package-runtime.sh` - установка APK в OpenWrt rootfs и запуск
  `tests/package-tests.sh`;
- `tests/package-tests.sh` - проверки внутри OpenWrt (состав пакетов, `awg`,
  проброс AWG-опций ucode-обработчиком, регистрация протокола и watchdog);
- `tests/luci/run.sh` - LuCI E2E: сборка APK и вызов runtime;
- `tests/luci/run-runtime.sh` - подготовка rootfs с LuCI, запуск OpenWrt и
  контейнера Playwright;
- `tests/luci/browser.js` - браузерный сценарий Playwright;
- `tests/luci/openwrt-init.sh` - сеть, тестовый интерфейс `awgtest` с peer
  `awgpeer`, заглушка `awg show all dump` для статуса/rpcd и запуск
  `/sbin/init`;
- `tests/luci/Dockerfile.browser` - слой образа Playwright с
  `@playwright/test`;
- `tests/vpn/run.sh` - VPN E2E: две OpenWrt VM в Docker, установка APK,
  настройка туннеля, профили обфускации, ping и реальные dump/rpcd;
- `tests/vpn/profiles.sh` - профильные UCI-значения и проверка полей dump;
- `tests/vpn/Dockerfile.qemu` - образ с QEMU/KVM, SSH-клиентом, `curl`,
  `sfdisk` и `e2fsprogs` для подготовки образа и запуска VM;
- `tests/vpn/prepare-image.sh` - подготовка базового образа OpenWrt x86_64
  (DHCP на `eth0`, SSH-ключ, удаление `99-default_network`);
- `tests/vpn/entrypoint.sh` - запуск одной VM внутри контейнера, HTTP-сервер
  APK и проброс SSH/UDP-портов через QEMU user network.

**Проверка изменений:** тесты проверяют пакеты, LuCI-пакет и VPN-туннель;
исходники пакетов они не меняют. После изменения `generate.py` или
`amneziawg-tools/files/amneziawg.uc` пересоберите APK (или запустите тесты
без `E2E_*_APK`, тогда SDK-сборка произойдёт автоматически).

## Требования

- Docker с работающим демоном и доступ к Интернету для загрузки образов,
  OpenWrt rootfs и зависимостей;
- соседний репозиторий `openwrt-package-ci` с `openwrt-build.sh` либо
  переменная `OPENWRT_BUILD_SH` с путём к нему;
- стандартные зависимости сборщика OpenWrt SDK (`curl`, `tar`, `make`, ...),
  если APK ещё не собраны;
- для VPN-теста: `/dev/kvm` на хосте (Docker пробрасывает его в VM-контейнеры;
  без KVM сценарий падает в медленный TCG-режим) и ~600 МБ на образ
  QEMU-раннера. Скачивание QEMU-образа и образ OpenWrt кешируются.

Ожидаемое размещение исходников:

```text
work/
|-- openwrt-package-ci/
|   `-- openwrt-build.sh
`-- amneziawg-openwrt-package/
    |-- amneziawg/
    |-- amneziawg-tools/
    |-- luci-proto-amneziawg/
    |-- openwrt-build.env
    `-- tests/
```

## Быстрый старт

Локальные проверки без сети и Docker (Python 3, Git, Node.js, POSIX shell):

```sh
sh tests/offline.sh

# Или отдельные сценарии:
python3 tests/generator-tests.py
node tests/luci/import-tests.js
sh tests/vpn/profile-tests.sh
sh tests/watchdog-tests.sh
sh tests/tools-shell-tests.sh
```

Первый сценарий проверяет фиксацию движущихся upstream-веток на локальных
Git-репозиториях, целостность снимка и допустимые diff стадий. Второй
изолированно проверяет импорт, экспорт и повторный импорт AWG-флагов,
ошибки сохранения и получения ключей, более 20 тысяч комбинаций AWG
валидаторов и все 32 комбинации отсутствующих/заполненных I1-I5 в
RPC-выражениях. Третий проверяет формат тестовых
профилей и обнаружение ошибок в разборе dump. Четвёртый выполняет
полный watchdog loop до заданного числа проходов с подменой UCI, DNS,
awg, системного времени, sleep и host-route команды. Пятый проверяет
миграцию cron и оболочку netifd без изменения настоящих /etc и сети.
Те же проверки запускаются заданием offline-tests в CI перед сборкой.

Offline-тесты не заменяют пакетные, браузерные и VPN E2E-тесты.
Дефект master WireGuard с диагностикой shell при пустом endpoint port
не меняется в AWG: тест проверяет, что peer пропущен и логируется один раз.
Унаследованная проверка IPv6 также не распознаёт некоторые сокращённые
литералы (`::1`, `2001:db8::`); это отдельная WG-upstream правка,
не часть исправления диапазона AWG.
Переход со старого APK на новый целиком (реальный apk upgrade, reload netifd)
не имитируется: тест миграции проверяет непосредственно uci-defaults.

Сборка и пакетные проверки из корня репозитория:

```sh
sh tests/run.sh
OPENWRT_VERSION=SNAPSHOT sh tests/run.sh
```

LuCI-проверки (отдельный запуск; Playwright-образ скачивается один раз):

```sh
sh tests/luci/run.sh
OPENWRT_VERSION=SNAPSHOT sh tests/luci/run.sh
```

VPN-проверки между двумя Docker-контейнерами с OpenWrt VM:

```sh
sh tests/vpn/run.sh
OPENWRT_VERSION=SNAPSHOT sh tests/vpn/run.sh
```

По умолчанию используется OpenWrt `SNAPSHOT` (master): обработчику
`amneziawg.uc` нужна поддержка ucode-протоколов netifd из master. Для
основной ветки используйте `SNAPSHOT`: значение `master` намеренно
отклоняется.

Для указания другого пути к общему сборщику:

```sh
OPENWRT_BUILD_SH=/path/to/openwrt-build.sh sh tests/run.sh
```

SDK, скачанные APK, образы VM и ключи кешируются в `.openwrt-build/` и
`tests/.artifacts/` (оба каталога в `.gitignore`). Образы VM для moving
`SNAPSHOT`/ `*-SNAPSHOT` обновляются на каждом запуске, чтобы не использовать
устаревший ABI ядра.

## Переменные окружения

| Переменная | Назначение |
|------------|------------|
| `OPENWRT_VERSION` | Версия OpenWrt (`SNAPSHOT` для master); по умолчанию `SNAPSHOT` |
| `OPENWRT_BUILD_SH` | Путь к общему `openwrt-build.sh` |
| `E2E_KMOD_APK`, `E2E_TOOLS_APK`, `E2E_LUCI_APK` | Готовые APK: пакетный тест использует первые два, LuCI-тест - все три, VPN-тест - первые два обязательно и третий для реального RPC; при задании сборка SDK пропускается |
| `OPENWRT_ROOTFS_IMAGE` | Альтернативный образ rootfs для пакетного/LuCI-теста (по умолчанию `ghcr.io/openwrt/rootfs:x86_64-$OPENWRT_VERSION`) |
| `E2E_KEEP=1` | Не удалять контейнеры и сеть после запуска (для отладки) |
| `E2E_SCREENSHOTS=1` | Сохранять скриншоты успешных шагов LuCI-теста |
| `E2E_PASSWORD` | Временный пароль root в LuCI-контейнере |
| `E2E_QEMU_IMAGE` | Имя образа QEMU-раннера (по умолчанию `amneziawg-vpn-qemu:latest`) |
| `E2E_REBUILD_VM_IMAGE=1` | Пересобрать базовый образ OpenWrt VM для VPN-теста заново |

## Архитектура и реализация

### Пакетный сценарий

`tests/run.sh` копирует общий сборщик в `.openwrt-build-e2e.sh` (он читает
`openwrt-build.env` относительно своего расположения), собирает
`build-target all` для `x86/64` и передаёт APK в `tests/package-runtime.sh`.
Runtime запускает официальный rootfs OpenWrt, устанавливает локальные APK
(`apk add --allow-untrusted`) и зависимости из feed, затем выполняет
`tests/package-tests.sh` на настоящем BusyBox ash. Используется один
контейнер; procd и права администратора хоста не нужны.

### LuCI-сценарий

`tests/luci/run.sh` собирает те же пакеты (или берёт готовые), а
`tests/luci/run-runtime.sh` готовит образ OpenWrt с `luci`, локальными
`kmod-amneziawg`, `amneziawg-tools` и `luci-proto-amneziawg`, отключает
`procd_add_jail` только в тестовом образе (непривилегированный Docker не
создаёт namespace-ы `ujail`), задаёт временный пароль root, запускает
`procd`/`ubus`/`rpcd`/`uhttpd` и Playwright-контейнер в общей Docker-сети.
Тестовый интерфейс `awgtest` создаётся в `/etc/config/network` с
`option auto '0'`, чтобы не требовать загруженного модуля ядра. Это два
контейнера: OpenWrt runtime и браузер Playwright.

### VPN-сценарий

`tests/vpn/run.sh` собирает APK (или берёт готовые), собирает образ
`amneziawg-vpn-qemu` и готовит базовый образ OpenWrt x86_64:
`tests/vpn/prepare-image.sh` скачивает
`openwrt-<версия>-x86-64-generic-ext4-combined.img.gz` (для релизов; для
`SNAPSHOT` - `openwrt-x86-64-generic-ext4-combined.img.gz`), распаковывает
раздел rootfs через `sfdisk`/`dd`, через `debugfs` записывает
`/etc/config/network` с DHCP на `eth0`, удаляет `/etc/board.d/99-default_network`
и кладёт эфемерный SSH-ключ в `/etc/dropbear/authorized_keys`.

Затем запускаются **два контейнера** (`amneziawg-vpn-a-*` и
`amneziawg-vpn-b-*`) в одной Docker-сети. В каждом `entrypoint.sh` создаёт
qcow2-оверлей поверх базового образа, поднимает HTTP-сервер с APK на порту
8000 и запускает `qemu-system-x86_64` с KVM (или TCG без `/dev/kvm`), QEMU
user network и пробросом:
SSH `127.0.0.1:2222 -> гость:22` и UDP `51820 -> гость:51820`. Гость получает
DHCP-адрес `10.0.2.15`, скачивает APK по `http://10.0.2.2:8000/...`, ставит
их, загружает `amneziawg.ko` и настраивает UCI-интерфейс `awgtest`
(`proto amneziawg`) и peer-секцию `awgpeer` типа `amneziawg_awgtest`.
Endpoint-ы peer-ов
указывают на IP Docker-контейнеров `172.x.x.x:51820`, поэтому UDP-трафик
туннеля идёт между двумя контейнерами, а не остаётся внутри одного.

## Тестирование

Пакетный сценарий проверяет:

- установку `kmod-amneziawg` и `amneziawg-tools`, наличие
  `/usr/bin/awg`, `/usr/bin/amneziawg_watchdog`,
  `/usr/bin/amneziawg_up_route`, `/lib/netifd/proto/amneziawg.uc`,
  `/etc/uci-defaults/16_amneziawg-tools` и `amneziawg.ko`;
- `awg genkey`, `awg pubkey`, `awg genpsk`;
- установленный `amneziawg.uc` с заглушками `ip`/`awg`/`ubus`/`nslookup`:
  - обработчик (из master `wireguard.uc`) не валидирует AWG-опции
    интерфейса, а передаёт их в конфигурацию `awg` (булевы опции
    нормализуются по правилам `config_get_bool`): проверяются пустые опции,
    `Jc/Jmin/Jmax/S1-S4`,
    ведущие нули (`0008`, `0205`, длинный префикс нулей), `0`, `65535`,
    `HeaderProtectionKey`, `H1-H4`, `I1`, range-поля и
    `PersistentKeepalive` пира (включая диапазон `N-M`);
  - значения AWG-опций, которые отклоняет LuCI (`Jc=abc`, `S1=65536`, `Jmin` без
    `Jmax`, `Jmin > Jmax`, `Jc > 0` без `Jmax`, коллизия `S1-S4`,
    `Hpk` с `S=11`, пересечение `H1` с дефолтом, невалидный Base64-ключ,
    `RekeyAfterTime=70000`, `I1=abc`), передаются службой в `awg` без
    изменений: это фиксирует, что
    валидация вынесена из proto-handler;
- передачу в `awg` всех 25 AWG-опций из UCI и отсутствие пустых опций в
  сгенерированном конфиге;
- запуск watchdog через ubus при `watchdog=1` и endpoint-имени у пира;
- регистрацию протокола `amneziawg` в netifd (`name`, `available`,
  `no_proto_task`, `renew-handler`, `config`/`setup`/`teardown`/`renew`).

LuCI-сценарий в настоящем Chromium проверяет:

- вход в LuCI, открытие интерфейса `awgtest` и вкладки `AmneziaWG Settings`;
- наличие всех 23 AWG-полей и обоих булевых флажков (всего 25 опций) и
  placeholder-подсказок у 12 полей, для которых они заданы (Jc/Jmin/Jmax,
  S1-S4, H1-H4, I1);
- все 10 правил из `VALIDATION.md` на всех полях (правило для bool-флажков
  проверяется сохранением значений 1/0):
  - `Jc/Jmin/Jmax/S1-S4`: нечисловые, дробные, отрицательные, `+5`, `-0`,
    огромные значения, `> 65535`, `0`/`65535`, ведущие нули, все 7 полей;
  - `Jmin` без `Jmax`, `Jmin > Jmax` в обе стороны, `Jc > 0` при `Jmax=0`
    (оба поля) и валидные сочетания;
  - коллизии размеров пакетов для всех 6 пар `S1-S4`;
  - `S1-S4 < 12` при `HeaderProtectionKey` для каждого из 4 полей и
    отсутствующий `S`, валидный канонический Base64-ключ;
  - `H1-H4`: формат, выход за `uint32`, перевёрнутые диапазоны, лишний
    дефис, валидные значения/диапазоны/границы, пересечения всех 6 пар и
    пересечения с дефолтами 1/2/3/4;
  - `HeaderProtectionKey`: невалидные символы, короткий/длинный, отсутствие
    и неканонический padding, валидный канонический ключ;
  - CPS `I1-I5`: позитивные теги для каждого поля, `<r 0>`, `<r 65535>`,
    нет тегов, пропущенный `>`, текст между/после тегов, пустой и
    неизвестный тег, `+` в числе, нечётный/пустой hex, дубли `<t>`/`<c>`,
    превышение 65535 на тег и в сумме;
  - все 6 u16-range полей (`N-M`, `N > M`, `> 65535`, мусор, валидные
    значения) и `PersistentKeepalive` пира в модалке peer;
- сохранение в UCI всех 23 AWG-полей и обоих булевых флажков (включение и
  выключение);
- экспорт конфигурации peer (проверяется текст `.client-config`, не QR): все
  AWG-строки интерфейса и `PersistentKeepalive`; выключенные AWG-флаги
  не экспортируются как активные директивы;
- полный импорт AWG-конфигурации: неверные и пустые boolean-строки
  отвергаются до изменения формы/UCI, даже если ниже есть повторная
  корректная директива; допустимые значения нормализуются;
  ошибки валидации при сохранении видны в окне импорта; все AWG-поля и
  флажки попадают в форму и UCI, импортированный peer с
  `PersistentKeepalive` сохраняется;
- импорт AWG-конфигурации как peer: невалидный `PersistentKeepalive`
  отклоняется сообщением "PersistentKeepAlive setting is invalid";
- rpcd `luci.amneziawg.getAwgInstances` возвращает все поля AWG из
  `awg show all dump` (включая `(hidden)` для ключа, `fwmark` и поля peer;
  отсутствующие I1-I5 возвращаются как JSON null);
- страница статуса показывает заполненные AWG-поля интерфейса, скрывает
  отсутствующие I1-I5 и показывает `every 20-30 seconds` для
  `PersistentKeepalive` диапазона пира;
- что невалидная форма не сохраняется в UCI, а валидные большие значения
  (`S1=65535` ... `S4=65532`, `RekeyAfterTime=20-30`) сохраняются через rpcd;
- отсутствие необработанных JavaScript-ошибок после входа.

Для теста статуса/rpcd в тестовом образе `/usr/bin/awg` заменяется
обёрткой: команда `awg show all dump` отдаёт заранее заданный вывод, все
остальные команды выполняет настоящий `awg` из пакета.

VPN-сценарий проверяет на двух OpenWrt VM в Docker-контейнерах:

- загрузку обеих VM и установку локальных `kmod-amneziawg` и
  `amneziawg-tools`; при обычной сборке также устанавливает LuCI APK в VM A
  для проверки реального RPC. Для готовых APK можно передать
  `E2E_LUCI_APK` вместе с `E2E_KMOD_APK`/`E2E_TOOLS_APK`. Без первого
  RPC-проверка явно пропускается, остальные VPN-проверки обязательны;
- последовательность **WG-compatible -> AWG (J/S/H/I, range) ->
  HeaderProtectionKey + RandomTrailers -> WG-compatible** на тех же двух VM;
- `ifdown` / удаление старого интерфейса / `ifup` через netifd/UCI между
  профилями; это проверяет повторную настройку и сброс параметров после
  пересоздания, но не обещает сброс опущенных полей при обычном syncconf;
- чтение всех 25 действующих AWG-значений из настоящего
  `awg show all dump` (включая типы полей и число колонок);
- `route_allowed_ips=1` с адресами /32: ICMP между VM, handshake и ненулевые
  RX/TX-счётчики в обоих направлениях для каждого профиля;
- реальный `luci.amneziawg.getAwgInstances` с настоящими данными ядра:
  соответствие 25 полей, peer/AllowedIPs/Keepalive и отсутствие выдачи
  приватного ключа и HeaderProtectionKey. Содержимое ключей не выводится.

Один прогон использует несколько профилей, а не отдельную пару VM для
каждой комбинации. Браузерный сценарий по-прежнему проверяет сохранение и
формы независимо от наличия модуля в хостовом ядре.

## Диагностика

При неуспехе LuCI-теста в `tests/.artifacts/` сохраняются `failures.txt`,
снимки экрана `failure-*.png` и HTML страниц `failure-*.html`. Для
сохранения временных контейнеров после проверки укажите `E2E_KEEP=1`.
В VPN-тесте `E2E_KEEP=1` оставляет оба VM-контейнера и Docker-сеть; консоль
VM доступна через `docker exec <контейнер> cat /tmp/console.log`, а вход -
`docker exec <контейнер> ssh -i /keys/id_ed25519 -p 2222 root@127.0.0.1`.
Результаты сборки, образы VM, ключи и снимки не коммитятся (`.gitignore`).

## Лицензия

Проект распространяется под лицензией из файла [LICENSE](../LICENSE).
