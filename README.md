# AmneziaWG OpenWrt Package

OpenWrt package definitions and build automation for AmneziaWG, including the kernel
module, userspace tools, and LuCI protocol support. The repository also provides automated
builds for supported OpenWrt targets.

Определения пакетов и автоматизация сборки AmneziaWG для OpenWrt: модуль ядра,
пользовательские утилиты и поддержка протокола в LuCI. Репозиторий также содержит
автоматическую сборку пакетов для поддерживаемых платформ OpenWrt.

## Описание

Вместо поддержки крупного ручного форка пакетов WireGuard для OpenWrt проект заново генерирует пакеты AmneziaWG из чистых исходников WireGuard для OpenWrt и LuCI. `generate.py` последовательно применяет к этой базе переименования и изменения, необходимые AmneziaWG.

Общая логика сборки через OpenWrt SDK и генерации матрицы CI вынесена в [openwrt-package-ci](https://github.com/karen07/openwrt-package-ci). В этом репозитории остаются исходники пакетов, `generate.py` и параметры конкретной сборки в `openwrt-build.env`.

[![Build OpenWrt AmneziaWG packages](https://github.com/karen07/amneziawg-openwrt-package/actions/workflows/openwrt-build.yml/badge.svg)](https://github.com/karen07/amneziawg-openwrt-package/actions/workflows/openwrt-build.yml)

## Содержание

- [Навигация](#%D0%BD%D0%B0%D0%B2%D0%B8%D0%B3%D0%B0%D1%86%D0%B8%D1%8F)
- [Разработка и проверка изменений](#%D1%80%D0%B0%D0%B7%D1%80%D0%B0%D0%B1%D0%BE%D1%82%D0%BA%D0%B0-%D0%B8-%D0%BF%D1%80%D0%BE%D0%B2%D0%B5%D1%80%D0%BA%D0%B0-%D0%B8%D0%B7%D0%BC%D0%B5%D0%BD%D0%B5%D0%BD%D0%B8%D0%B9)
- [Тесты](#%D1%82%D0%B5%D1%81%D1%82%D1%8B)
- [Сборка](#%D1%81%D0%B1%D0%BE%D1%80%D0%BA%D0%B0)
  - [Установка на роутер](#%D1%83%D1%81%D1%82%D0%B0%D0%BD%D0%BE%D0%B2%D0%BA%D0%B0-%D0%BD%D0%B0-%D1%80%D0%BE%D1%83%D1%82%D0%B5%D1%80)
  - [Сборка для роутера без установки](#%D1%81%D0%B1%D0%BE%D1%80%D0%BA%D0%B0-%D0%B4%D0%BB%D1%8F-%D1%80%D0%BE%D1%83%D1%82%D0%B5%D1%80%D0%B0-%D0%B1%D0%B5%D0%B7-%D1%83%D1%81%D1%82%D0%B0%D0%BD%D0%BE%D0%B2%D0%BA%D0%B8)
  - [Сборка с явными target/subtarget/pkgarch](#%D1%81%D0%B1%D0%BE%D1%80%D0%BA%D0%B0-%D1%81-%D1%8F%D0%B2%D0%BD%D1%8B%D0%BC%D0%B8-targetsubtargetpkgarch)
  - [Матрица GitHub Actions](#%D0%BC%D0%B0%D1%82%D1%80%D0%B8%D1%86%D0%B0-github-actions)
  - [Процесс GitHub Actions](#%D0%BF%D1%80%D0%BE%D1%86%D0%B5%D1%81%D1%81-github-actions)
  - [Артефакты релиза](#%D0%B0%D1%80%D1%82%D0%B5%D1%84%D0%B0%D0%BA%D1%82%D1%8B-%D1%80%D0%B5%D0%BB%D0%B8%D0%B7%D0%B0)
  - [Генерация из upstream-пакетов WireGuard](#%D0%B3%D0%B5%D0%BD%D0%B5%D1%80%D0%B0%D1%86%D0%B8%D1%8F-%D0%B8%D0%B7-upstream-%D0%BF%D0%B0%D0%BA%D0%B5%D1%82%D0%BE%D0%B2-wireguard)
  - [Установка готовых `.apk`](#%D1%83%D1%81%D1%82%D0%B0%D0%BD%D0%BE%D0%B2%D0%BA%D0%B0-%D0%B3%D0%BE%D1%82%D0%BE%D0%B2%D1%8B%D1%85-apk)
- [Структура проекта](#%D1%81%D1%82%D1%80%D1%83%D0%BA%D1%82%D1%83%D1%80%D0%B0-%D0%BF%D1%80%D0%BE%D0%B5%D0%BA%D1%82%D0%B0)
- [Чем этот проект отличается](#%D1%87%D0%B5%D0%BC-%D1%8D%D1%82%D0%BE%D1%82-%D0%BF%D1%80%D0%BE%D0%B5%D0%BA%D1%82-%D0%BE%D1%82%D0%BB%D0%B8%D1%87%D0%B0%D0%B5%D1%82%D1%81%D1%8F)
  - [1. Автопатч исходного WireGuard](#1-%D0%B0%D0%B2%D1%82%D0%BE%D0%BF%D0%B0%D1%82%D1%87-%D0%B8%D1%81%D1%85%D0%BE%D0%B4%D0%BD%D0%BE%D0%B3%D0%BE-wireguard)
  - [2. Отдельный пакет модуля ядра OpenWrt](#2-%D0%BE%D1%82%D0%B4%D0%B5%D0%BB%D1%8C%D0%BD%D1%8B%D0%B9-%D0%BF%D0%B0%D0%BA%D0%B5%D1%82-%D0%BC%D0%BE%D0%B4%D1%83%D0%BB%D1%8F-%D1%8F%D0%B4%D1%80%D0%B0-openwrt)
  - [3. Нормальная цепочка зависимостей пакетов](#3-%D0%BD%D0%BE%D1%80%D0%BC%D0%B0%D0%BB%D1%8C%D0%BD%D0%B0%D1%8F-%D1%86%D0%B5%D0%BF%D0%BE%D1%87%D0%BA%D0%B0-%D0%B7%D0%B0%D0%B2%D0%B8%D1%81%D0%B8%D0%BC%D0%BE%D1%81%D1%82%D0%B5%D0%B9-%D0%BF%D0%B0%D0%BA%D0%B5%D1%82%D0%BE%D0%B2)
  - [4. Поддержка готовых сборок и локальной разработки](#4-%D0%BF%D0%BE%D0%B4%D0%B4%D0%B5%D1%80%D0%B6%D0%BA%D0%B0-%D0%B3%D0%BE%D1%82%D0%BE%D0%B2%D1%8B%D1%85-%D1%81%D0%B1%D0%BE%D1%80%D0%BE%D0%BA-%D0%B8-%D0%BB%D0%BE%D0%BA%D0%B0%D0%BB%D1%8C%D0%BD%D0%BE%D0%B9-%D1%80%D0%B0%D0%B7%D1%80%D0%B0%D0%B1%D0%BE%D1%82%D0%BA%D0%B8)
  - [5. Сборки OpenWrt 25.12+ на основе APK](#5-%D1%81%D0%B1%D0%BE%D1%80%D0%BA%D0%B8-openwrt-2512-%D0%BD%D0%B0-%D0%BE%D1%81%D0%BD%D0%BE%D0%B2%D0%B5-apk)
- [Что добавляется поверх WireGuard](#%D1%87%D1%82%D0%BE-%D0%B4%D0%BE%D0%B1%D0%B0%D0%B2%D0%BB%D1%8F%D0%B5%D1%82%D1%81%D1%8F-%D0%BF%D0%BE%D0%B2%D0%B5%D1%80%D1%85-wireguard)
- [Для кого этот проект](#%D0%B4%D0%BB%D1%8F-%D0%BA%D0%BE%D0%B3%D0%BE-%D1%8D%D1%82%D0%BE%D1%82-%D0%BF%D1%80%D0%BE%D0%B5%D0%BA%D1%82)
- [Не цели проекта](#%D0%BD%D0%B5-%D1%86%D0%B5%D0%BB%D0%B8-%D0%BF%D1%80%D0%BE%D0%B5%D0%BA%D1%82%D0%B0)
- [Краткая памятка](#%D0%BA%D1%80%D0%B0%D1%82%D0%BA%D0%B0%D1%8F-%D0%BF%D0%B0%D0%BC%D1%8F%D1%82%D0%BA%D0%B0)
- [Лицензия](#%D0%BB%D0%B8%D1%86%D0%B5%D0%BD%D0%B7%D0%B8%D1%8F)

## Навигация

Для установки пакета на роутер см. разделы [Сборка](#%D1%81%D0%B1%D0%BE%D1%80%D0%BA%D0%B0) и [Установка на роутер](#%D1%83%D1%81%D1%82%D0%B0%D0%BD%D0%BE%D0%B2%D0%BA%D0%B0-%D0%BD%D0%B0-%D1%80%D0%BE%D1%83%D1%82%D0%B5%D1%80). Если нужно собирать или публиковать пакеты для нескольких целей, смотрите [Матрица GitHub Actions](#%D0%BC%D0%B0%D1%82%D1%80%D0%B8%D1%86%D0%B0-github-actions) и [Артефакты релиза](#%D0%B0%D1%80%D1%82%D0%B5%D1%84%D0%B0%D0%BA%D1%82%D1%8B-%D1%80%D0%B5%D0%BB%D0%B8%D0%B7%D0%B0). Раздел [Чем этот проект отличается](#%D1%87%D0%B5%D0%BC-%D1%8D%D1%82%D0%BE%D1%82-%D0%BF%D1%80%D0%BE%D0%B5%D0%BA%D1%82-%D0%BE%D1%82%D0%BB%D0%B8%D1%87%D0%B0%D0%B5%D1%82%D1%81%D1%8F) объясняет отличия от обычных пакетов WireGuard.

## Разработка и проверка изменений

**Опорные символы для изменения поведения:**

1. `generate.py:AwgOpt` - модель AWG-опций; `generate.py:STAGES`, `parse_args`/`main` и `update_kmod`/`update_tools`/`update_luci` - стадии генерации пакетов (`run` - только запуск внешних команд); перед правкой файла пакета проверяйте, не перезаписывается ли он генератором.
1. `amneziawg-tools/files/amneziawg.uc` - netifd ucode-обработчик протокола (`config`, `setup`, `teardown`, `renew`), полученный из master `wireguard.uc`; изменение опций затрагивает также UCI и LuCI.

**Основные точки изменения:**

- `generate.py` - генерация/обновление определений пакетов из upstream;
- `amneziawg/Makefile` - параметры kernel module;
- `amneziawg-tools/Makefile` - userspace-утилиты;
- `luci-proto-amneziawg/Makefile` - компонент LuCI;
- `luci-proto-amneziawg/root/usr/share/luci/menu.d/luci-proto-amneziawg.json` - маршрут страницы состояния и зависимость от разрешения LuCI ACL;
- `luci-proto-amneziawg/root/usr/share/rpcd/acl.d/luci-amneziawg.json` - разрешения для чтения статуса и вызовов генерации ключей через ubus;
- `amneziawg-tools/files/amneziawg.uc` - интеграция протокола с OpenWrt (netifd ucode-обработчик);
- `openwrt-build.env` - параметры CI;
- `.github/workflows/openwrt-build.yml` - автоматическая сборка;
- `tests/` - Docker-тесты пакетов, LuCI и VPN-туннеля.

**Восстановление этапов генерации:** `rebuild-commits.sh` сначала заново собирает первый коммит `Add AmneziaWG package generator and build scripts` из текущего рабочего дерева (включая `generate.py`, документацию и тесты), затем вызывает `generate.py` для стадий `vanilla`, `files`, `text`, `awg-kmod`, `awg-tools` и `awg-luci`, делая отдельный Git-коммит после каждой стадии, и проверяет, что всего получилось 7 коммитов. Новая история собирается во временном worktree, поэтому ветка и рабочее дерево меняются только после успешного завершения всех стадий; при ошибке ветка остаётся прежней. Для обычной правки пакета достаточно `generate.py`; для изменения истории `main` используйте `rebuild-commits.sh` (обычные коммиты в `main` не добавляются). Перед использованием скрипта проверяйте состояние Git и ожидаемый результат генерации.

**Граница UI и прав:** запись нового действия в LuCI требует проверить не только страницу, но и `menu.d` и `rpcd/acl.d`. В ACL чтение `getAwgInstances` отличается от разрешённых операций генерации ключей `generateKeyPair`, `getPublicAndPrivateKeyFromPrivate` и `generatePsk`. Изменения этих прав в генерируемом пакете должны быть согласованы с соответствующим преобразованием в `generate.py`.

**Проверка изменений:** Генерируемые файлы пакетов зависят от `generate.py`: перед ручной правкой определите, не будет ли она перезаписана следующей генерацией. Проверяйте согласованность модуля ядра, userspace и LuCI с целевой версией OpenWrt; не считайте успешный workflow доказательством работы протокола на роутере.

**Типовые изменения:**

- Изменение процесса обновления upstream: редактируйте `generate.py`, учитывая режимы `tools`, `luci`, `kmod`, `all` и стадии генерации.
- Изменение сборочных зависимостей: согласуйте `amneziawg/Makefile`, `amneziawg-tools/Makefile` и `luci-proto-amneziawg/Makefile`.

**Источник истины:** `generate.py` создаёт содержимое пакетов из upstream с последующими преобразованиями. Ручные изменения сгенерированных файлов могут быть потеряны при обновлении; сначала определите стадию, на которой нужно вносить правку.

## Тесты

Docker-тесты пакетов, LuCI и настоящего VPN-туннеля лежат в [tests/](tests/README.md):

- `sh tests/run.sh` - пакетный E2E в OpenWrt rootfs: APK, `awg`, проверки
  установленного `amneziawg.uc` в OpenWrt SNAPSHOT;
- `sh tests/luci/run.sh` - LuCI E2E: OpenWrt + Playwright/Chromium, валидаторы
  и сохранение настроек через rpcd;
- `sh tests/vpn/run.sh` - VPN E2E: два Docker-контейнера, в каждом OpenWrt VM
  (QEMU/KVM), реальный `amneziawg.ko`, конфигурации WG-compatible, AWG с обфускацией и HeaderProtectionKey, ping, восстановление после пересоздания интерфейса и реальный RPC-статус при наличии LuCI APK.

## Сборка

`openwrt-build.sh` теперь хранится в [openwrt-package-ci](https://github.com/karen07/openwrt-package-ci). Для локального запуска можно клонировать `openwrt-package-ci` рядом с этим репозиторием и временно сделать ссылку:

```sh
ln -s ../openwrt-package-ci/openwrt-build.sh ./openwrt-build.sh
```

После этого доступны те же три режима:

```text
install       определить параметры по SSH, собрать пакет и установить на роутер
build-router  определить target/arch по SSH, но использовать указанную версию OpenWrt
build-target  собрать по явно указанным version/target/subtarget/pkgarch
```

Поддерживаемые значения package:

```text
all
kmod-amneziawg
amneziawg-tools
luci-proto-amneziawg
```

### Установка на роутер

```sh
./openwrt-build.sh install all router
```

Скрипт:

1. подключается к роутеру по SSH;
1. читает `/etc/os-release`;
1. определяет `VERSION`, `OPENWRT_BOARD`, `OPENWRT_ARCH`;
1. скачивает подходящий OpenWrt SDK;
1. копирует локальные пакеты в SDK;
1. собирает выбранные пакеты;
1. копирует `.apk` на роутер;
1. устанавливает пакет через `apk add --allow-untrusted`.

Можно собрать и установить один пакет:

```sh
./openwrt-build.sh install kmod-amneziawg router
./openwrt-build.sh install amneziawg-tools router
./openwrt-build.sh install luci-proto-amneziawg router
```

Для чистой установки обычно лучше использовать:

```sh
./openwrt-build.sh install all router
```

### Сборка для роутера без установки

```sh
./openwrt-build.sh build-router all router 25.12.6
```

Скрипт возьмет `OPENWRT_BOARD` и `OPENWRT_ARCH` с роутера, но SDK скачает для указанной версии OpenWrt.

Сохранить результат в отдельную папку:

```sh
./openwrt-build.sh build-router all router 25.12.6 awgrelease
```

### Сборка с явными target/subtarget/pkgarch

```sh
./openwrt-build.sh build-target all 25.12.6 x86 64 x86_64 awgrelease
```

Этот режим удобен для CI и GitHub Actions, потому что не требует доступа к роутеру.

Формат:

```text
./openwrt-build.sh build-target <package> <version> <target> <subtarget> <pkgarch> [output-dir]
```

Пример для одного пакета:

```sh
./openwrt-build.sh build-target luci-proto-amneziawg 25.12.6 x86 64 x86_64 awgrelease
```

После локальной сборки временную ссылку можно удалить:

```sh
rm ./openwrt-build.sh
```

### Матрица GitHub Actions

`openwrt-matrix.py` из [openwrt-package-ci](https://github.com/karen07/openwrt-package-ci) генерирует matrix для OpenWrt targets/subtargets по данным с `https://mirror.berlin.freifunk.net/downloads.openwrt.org`.

Формат:

```text
../openwrt-package-ci/openwrt-matrix.py <version> [include] [exclude]
```

`include` и `exclude` - это comma-separated patterns для `target` или `target/subtarget`.

Поддерживаются, например:

```text
*
all
x86
x86/*
x86/64
mediatek/filogic
x86/64,mediatek/filogic
microchipsw/*
```

Примеры:

```sh
../openwrt-package-ci/openwrt-matrix.py 25.12.6
../openwrt-package-ci/openwrt-matrix.py 25.12.6 'x86/*'
../openwrt-package-ci/openwrt-matrix.py 25.12.6 'x86/64,mediatek/filogic'
../openwrt-package-ci/openwrt-matrix.py 25.12.6 '*' 'microchipsw/lan969x'
../openwrt-package-ci/openwrt-matrix.py 25.12.6 'all' 'microchipsw/*' --pretty
```

То же самое можно задавать через options:

```sh
../openwrt-package-ci/openwrt-matrix.py 25.12.6 --include 'x86/64,mediatek/filogic' --exclude 'microchipsw/*' --pretty
```

Скрипт написан на Python standard library и не требует сторонних Python-зависимостей.

Он возвращает элементы вида:

```json
{
  "tag": "25.12.6",
  "target": "x86",
  "subtarget": "64",
  "board": "x86/64",
  "pkgarch": "x86_64"
}
```

Если задан `$GITHUB_OUTPUT`, скрипт дополнительно пишет туда `job-config=<json>`. Это поведение можно отключить флагом `--no-github-output`.

В GitHub Actions этот список используется для параллельной сборки `.apk` под разные OpenWrt targets.

### Процесс GitHub Actions

Workflow `.github/workflows/openwrt-build.yml` остается точкой входа этого репозитория и вызывает reusable workflow из [openwrt-package-ci](https://github.com/karen07/openwrt-package-ci).

Он запускается:

- по push тега вида `v*.*.*`;
- вручную через `workflow_dispatch`;
- из другого workflow через `workflow_call`.

Для ручного запуска можно выбрать:

| Параметр | Значение |
| --------- | ---------------------------------------------------------------------- |
| `version` | OpenWrt version, например `25.12.6`. |
| `package` | `all`, `kmod-amneziawg`, `amneziawg-tools` или `luci-proto-amneziawg`. |
| `include` | Include patterns для target/subtarget. По умолчанию: `*`. |
| `exclude` | Exclude patterns. По умолчанию: `microchipsw/lan969x`. |

### Артефакты релиза

Для стабильных версий GitHub Actions собирает `.apk` пакеты и прикладывает их к GitHub Release с тегом OpenWrt версии, например `v25.12.6`; для `SNAPSHOT`/`*-SNAPSHOT` `.apk` публикуются только как артефакты workflow без Release.

Формат имени release artifact:

```text
<package>_v<VERSION>_<OPENWRT_ARCH>_<TARGET>_<SUBTARGET>.apk
```

Примеры:

```text
kmod-amneziawg_v25.12.6_x86_64_x86_64.apk
amneziawg-tools_v25.12.6_aarch64_cortex-a53_mediatek_filogic.apk
luci-proto-amneziawg_v25.12.6_aarch64_cortex-a53_qualcommax_ipq807x.apk
```

В имени файла:

- `<VERSION>` - версия OpenWrt;
- `<OPENWRT_ARCH>` - значение `OPENWRT_ARCH` или package architecture;
- `<TARGET>` и `<SUBTARGET>` - OpenWrt target/subtarget, для которых собран пакет.

### Генерация из upstream-пакетов WireGuard

`generate.py` полностью формирует локальные каталоги `amneziawg-tools`, `luci-proto-amneziawg` и `amneziawg` из upstream-источников.

По умолчанию используются:

```text
OPENWRT_REPO=https://github.com/openwrt/openwrt.git
OPENWRT_REF=master
LUCI_REPO=https://github.com/openwrt/luci.git
LUCI_REF=master
```

Запуск:

```sh
./generate.py all
```

Только tools:

```sh
./generate.py tools
```

Только LuCI:

```sh
./generate.py luci
```

Только kernel package:

```sh
./generate.py kmod
```

Проверить актуальность закреплённых версий AmneziaWG tools/kernel module и upstream-контракт, ничего не обновляя:

```sh
./generate.py check
```

Версии AmneziaWG фиксируются в `generate.py`.

Для проверки соответствия существующих пакетов генератору:

```sh
./generate.py check-generated
sh tests/offline.sh
```

`check-generated` формирует независимое дерево из свежего снимка upstream и
сравнивает содержимое, исполняемые биты и символические ссылки. Если
upstream уже изменился, отличия ожидаемы; команда ничего не перезаписывает
в рабочем дереве. Обычный `check` проверяет контракт AWG, а не содержимое
сгенерированных каталогов.

`luci-proto-amneziawg` генерируется из текущего `luci-proto-wireguard` (ветка master). Makefile повторяет upstream; локальные отличия - `include $(TOPDIR)/feeds/luci/luci.mk` (пакет собирается вне дерева LuCI), явный `PKG_NAME:=luci-proto-amneziawg` (локальная сборка кладёт пакет в каталог с другим именем, поэтому имя нельзя вывести из каталога) и maintainer/copyright. В upstream-варианте Makefile `PKG_NAME` не добавляется: там каталог уже называется `luci-proto-amneziawg`. Версию пакета задаёт `luci.mk`; при сборке вне git-репозитория LuCI `openwrt-build.sh` из `openwrt-package-ci` подставляет `PKG_SRC_VERSION` из git-истории исходного репозитория в формате LuCI (`yy.jjj.sssss~hash`). Master-опции `watchdog`, `watchdog_interval`, `handshake_check`, `tunlink` и per-peer флаг `watchdog` сохраняются: их поддерживает ucode-обработчик и watchdog.

Если upstream версия tools или kernel module изменилась, `generate.py` останавливается и требует сначала вручную проверить изменения AWG и обновить соответствующую константу.

В сгенерированных Makefile версия указывается один раз: для версии без дефиса используется `PKG_VERSION`, а при наличии дефиса - `PKG_UPSTREAM_VERSION`. Например, `PKG_UPSTREAM_VERSION:=1.2.3-4` преобразуется в `PKG_VERSION:=$(subst -,.,$(PKG_UPSTREAM_VERSION))`: APK не принимает дефис внутри версии и допускает его только в суффиксе `-r`. URL тега upstream, имя архива, каталог сборки и версия модуля используют исходную версию через переменную.

Для upstream версий tools и kernel module разрешены только непустые группы ASCII-цифр, разделённые точками или дефисами. После замены дефисов на точки версия должна соответствовать `[0-9]+(?:\.[0-9]+)*`. Любой другой формат (буквы, `+`, `_`, пробелы, соседние или крайние разделители) останавливает генерацию до обращения к upstream. Это намеренно более строгое ограничение, чем полная грамматика APK.

Генерацию можно остановить на любом промежуточном этапе. Это позволяет разложить обновление на отдельные небольшие Git-коммиты; для истории `main` используйте `rebuild-commits.sh`, ручной способ ниже - для отладки и просмотра:

```sh
# Получаем самый свежий upstream один раз на все этапы.
tmp=$(mktemp -d)
snapshot="$tmp/upstream"
trap 'rm -rf "$tmp"' EXIT
./generate.py snapshot --snapshot-dir "$snapshot"

# 1. Чистая upstream WireGuard база. kmod-amneziawg отсутствует.
./generate.py all --vanilla-only --snapshot-dir "$snapshot"
git add -A && git commit -m 'Import vanilla WireGuard packages'

# 2. Только переименование путей и файлов.
./generate.py all --rename-files-only --snapshot-dir "$snapshot"
git add -A && git commit -m 'Rename WireGuard package files to AmneziaWG'

# Старое имя опции оставлено как alias:
# ./generate.py all --rename-only

# 3. Плюс текстовые WireGuard/wg -> AmneziaWG/awg замены.
./generate.py all --rename-text-only --snapshot-dir "$snapshot"
git add -A && git commit -m 'Rename WireGuard identifiers to AmneziaWG'

# 4. Пакет модуля ядра (первый общий AWG слой).
./generate.py all --stage awg-kmod --snapshot-dir "$snapshot"
git add -A && git commit -m 'Add AmneziaWG kernel module package'

# 5. AWG-изменения в amneziawg-tools и proto-скрипте.
./generate.py all --stage awg-tools --snapshot-dir "$snapshot"
git add -A && git commit -m 'Add AmneziaWG tools and proto script changes'

# 6. AWG-изменения в LuCI: параметры, валидаторы, импорт/экспорт, статус.
./generate.py all --stage awg-luci --snapshot-dir "$snapshot"
git add -A && git commit -m 'Add AmneziaWG LuCI changes'

```

То же самое можно задавать одной опцией `--stage`:

```sh
./generate.py all --stage vanilla --snapshot-dir "$snapshot"
./generate.py all --stage files --snapshot-dir "$snapshot"
./generate.py all --stage text --snapshot-dir "$snapshot"
./generate.py all --stage awg-kmod --snapshot-dir "$snapshot"
./generate.py all --stage awg-tools --snapshot-dir "$snapshot"
./generate.py all --stage awg-luci --snapshot-dir "$snapshot"
```

Каждый режим строит целевое состояние заново из WireGuard базы, а не продолжает мутировать результат предыдущего запуска. При передаче одного `--snapshot-dir` все стадии используют один снимок исходников. `rebuild-commits.sh` сам создаёт свежий снимок при каждом запуске, включая архивы закреплённых версий AWG, проверяет типы и пути изменений каждой стадии и сравнивает итог с чистой однопроходной генерацией. При ошибке исходная ветка не меняется. Поэтому diff между соседними коммитами содержит только изменения соответствующего этапа. Промежуточные состояния (все стадии до `awg-luci`) предназначены прежде всего для review/diff и не обязаны собираться как полноценный AmneziaWG пакет.

`OPENWRT_REPO`, `OPENWRT_REF`, `LUCI_REPO` и `LUCI_REF` можно переопределить через переменные окружения.

Сам `generate.py` делает sparse checkout только нужных upstream директорий, а не клонирует весь OpenWrt и LuCI целиком.

### Установка готовых `.apk`

Если пакеты уже собраны в GitHub Releases, их можно скачать и установить вручную на роутере.

Обычно проще держать все три `.apk` рядом и передать их в `apk` одной командой:

```sh
apk add --allow-untrusted ./kmod-amneziawg_*.apk ./amneziawg-tools_*.apk ./luci-proto-amneziawg_*.apk
```

Так `apk` видит все локальные пакеты одновременно и может обработать зависимости между ними.

## Структура проекта

```text
amneziawg-openwrt-package/
|-- .github/workflows/openwrt-build.yml
|-- assets/amneziawg.svg
|-- assets/amneziawg_disabled.svg
|-- openwrt-build.env
|-- generate.py
|-- amneziawg/
|-- amneziawg-tools/
`-- luci-proto-amneziawg/
```

Основные компоненты:

| Путь | Назначение |
| ----------------------- | ------------------------------------------------------- |
| `openwrt-build.env` | Параметры пакетов для общего CI. |
| `.github/workflows/openwrt-build.yml` | Caller reusable workflow из `openwrt-package-ci`. |
| `assets/` | Исходники иконок протокола LuCI: `amneziawg.svg` и `amneziawg_disabled.svg`; в `luci-proto-amneziawg` не входят, переносятся в luci-base (`modules/luci-base/htdocs/luci-static/resources/icons/`), как у `wireguard`. Происхождение знака и лицензию см. в разделе "Лицензия". |
| `generate.py` | Генерация целевого состояния пакетов из upstream-источников по стадиям `vanilla`, `files`, `text`, `awg-kmod`, `awg-tools`, `awg-luci`. |
| `amneziawg/` | Сгенерированный OpenWrt kernel package для модуля AmneziaWG. |
| `amneziawg-tools/` | Userspace tools и netifd proto script. |
| `luci-proto-amneziawg/` | LuCI protocol package для настройки AmneziaWG. |

Пакеты:

- `kmod-amneziawg` - kernel module package для AmneziaWG.
- `amneziawg-tools` - userspace tools и netifd protocol script.
- `luci-proto-amneziawg` - LuCI интерфейс для настройки AmneziaWG.

## Чем этот проект отличается

### 1. Автопатч исходного WireGuard

`amneziawg-tools`, `luci-proto-amneziawg` и `kmod-amneziawg` не ведутся как ручной форк. Их целевое состояние полностью генерируется через `generate.py`:

1. из upstream OpenWrt берется ванильный пакет `wireguard-tools`;
1. из upstream LuCI берется ванильный пакет `luci-proto-wireguard`;
1. WireGuard пути, имена файлов и идентификаторы переименовываются в AmneziaWG;
1. добавляются только AmneziaWG специфичные параметры и небольшие необходимые изменения;
1. на стадии `awg-kmod` генерируется `amneziawg/Makefile` с версией из `AWG_KERNEL_VERSION` (на более ранних стадиях каталога `amneziawg/` нет);
1. иконки LuCI `amneziawg.svg` и `amneziawg_disabled.svg` лежат в `assets/` и переносятся в luci-base (`modules/luci-base/htdocs/luci-static/resources/icons/`) вместе с маппингом `devtype == 'amneziawg'` в `network.js`; в сам пакет `luci-proto-amneziawg` иконки не входят, как и у `luci-proto-wireguard`;

Переводы в репозиторий не включаются: строки `_()` протокольных пакетов LuCI собирает в `modules/luci-base/po/templates/base.pot` (`build/mkbasepot.sh`), как и для остальных `protocols/`.

Это упрощает обновление под новые версии OpenWrt и LuCI. Вместо ручного переноса больших кусков кода можно заново взять чистую upstream базу и применить проектный патч.

### 2. Отдельный пакет модуля ядра OpenWrt

`kmod-amneziawg` оформлен как отдельный OpenWrt kernel package. Его `Makefile` не является отдельным ручным source-файлом: `generate.py` создаёт его на стадии `awg-kmod`, подставляя `AWG_KERNEL_VERSION`. На стадиях до `awg-kmod` каталог `amneziawg/` отсутствует, поскольку ванильного WireGuard-пакета, из которого его можно было бы получить rename-ом, нет.

### 3. Нормальная цепочка зависимостей пакетов

Зависимости задаются на уровне OpenWrt пакетов, а не только логикой install скрипта.

```text
luci-proto-amneziawg
`-- depends on amneziawg-tools
    `-- depends on kmod-amneziawg
```

Это важно: LuCI пакет не должен устанавливаться как независимая оболочка без backend/tools, а tools не должны устанавливаться без kernel module.

При установке всех пакетов порядок выглядит так:

1. `kmod-amneziawg`
1. `amneziawg-tools`
1. `luci-proto-amneziawg`

### 4. Поддержка готовых сборок и локальной разработки

Проект рассчитан на два сценария:

- готовые `.apk` сборки через GitHub Actions и GitHub Releases;
- локальная сборка из текущего рабочего дерева через OpenWrt SDK.

Это удобно для разработки: можно менять локальные файлы пакетов и сразу собирать их под конкретный роутер или target/subtarget.

### 5. Сборки OpenWrt 25.12+ на основе APK

Проект ориентирован на новые версии OpenWrt с `.apk` пакетами.

Обработчик `amneziawg.uc` и LuCI-опции watchdog берутся из OpenWrt master и
требуют OpenWrt master (`SNAPSHOT`) с поддержкой ucode-протоколов netifd.
Для ветки 25.12 используйте предыдущий релиз пакета.

Старые OpenWrt версии с `.ipk` и opkg не являются целью этого проекта.

## Что добавляется поверх WireGuard

В `amneziawg-tools` и `luci-proto-amneziawg` добавляются AmneziaWG специфичные параметры.

Базовые параметры маскировки:

```text
Jc, Jmin, Jmax
S1, S2, S3, S4
H1, H2, H3, H4
I1, I2, I3, I4, I5
```

Параметры AWG 3.0:

```text
HeaderProtectionKey
ContentPaddingAddition
RekeyAfterTime
RekeyTimeout
RejectAfterTime
KeepaliveTimeout
MaxHandshakeAttempts
```

Параметры AWG 3.1:

```text
RandomTrailers
DisableCookies
```

Тип `u16_range_t` в `amneziawg-tools` хранит 16-битные границы; контракт и LuCI ограничивают диапазон значений `0-65535`, но текущий парсер tools пока принимает значения до `UINT32_MAX` с усечением (исправление предложено upstream в `VALIDATION.md`):

```text
ContentPaddingAddition  0-65535 bytes
RekeyAfterTime          0-65535 seconds
RekeyTimeout            0-65535 seconds
RejectAfterTime         0-65535 seconds
KeepaliveTimeout        0-65535 seconds
MaxHandshakeAttempts    0-65535 attempts
PersistentKeepalive     0-65535 seconds
```

В UCI новые CamelCase имена преобразуются в `snake_case`, например:

```text
HeaderProtectionKey -> awg_header_protection_key
ContentPaddingAddition -> awg_content_padding_addition
RandomTrailers -> awg_random_trailers
```

`AdvancedSecurity` (`[Peer]`, per-peer) распознаётся upstream `amneziawg-tools`, но в этом пакете не поддерживается: модуль ядра только принимает и возвращает флаг без per-peer состояния, а userspace UAPI отклоняет пира с этим флагом. Поэтому в UCI/LuCI эта опция не добавлена.

В AWG 3.1 `PersistentKeepalive` может быть как одним значением, так и диапазоном:

```text
25
20-30
```

Поэтому обработчик протокола и LuCI передают это поле как строку, а `status.js` не приводит его к числу. LuCI проверяет `N` или `N-M` при `0 <= N <= M <= 65535` (`awgCheckU16Range`), ucode-обработчик проверяет тот же диапазон перед передачей поля в `awg syncconf`.

LuCI проверяет `Jc`, `Jmin`, `Jmax`, `S1`-`S4` как десятичные uint16 (`and(uinteger,range(0,65535))`; валидаторы дополнительно требуют только цифры через `awgCheckUint16`, поэтому `-0`/`+0` и дробные значения отклоняются), условие `Jmin <= Jmax` (отсутствующее значение считается 0), требование `Jmax > 0` при `Jc > 0`, попарную различность размеров пакетов `148+S1`, `92+S2`, `64+S3`, `32+S4`, наличие всех `S1`-`S4` и значение не меньше 12 при заданном `HeaderProtectionKey`, формат `H1`-`H4` (`N` или `N-M` при `0 <= N <= M <= 4294967295`) и непересечение их эффективных диапазонов с учётом значений по умолчанию 1/2/3/4, канонический Base64-ключ `HeaderProtectionKey` 32 байта, синтаксис `I1`-`I5` (только теги `<b 0xHEX>` с непустым hex чётной длины, `<c>`, `<t>`, `<r N>`, `<rc N>`, `<rd N>`; не более одного `<t>` и `<c>`; сумма не больше 65535), `N` или `N-M` при `0 <= N <= M <= 65535` для всех шести интерфейсных range-полей и `PersistentKeepalive`, а также булевы флажки `RandomTrailers`/`DisableCookies`. Для `Jc`/`Jmin`/`Jmax`/`S1`-`S4` значение 0 отключает соответствующий механизм. Совпадающие размеры пакетов и `Jc > 0` без `Jmax` - осознанно более строгие policy-проверки; `Jmin > Jmax` - обязательное правило безопасности, которого пока нет в tools/ядре (в amneziawg-go отклоняется). Остальные расхождения текущих tools/ядра с контрактом и предложения upstream перечислены в `VALIDATION.md`.

`amneziawg.uc` основан на master-обработчике `wireguard.uc`: он переводит AWG-опции из UCI в конфигурацию и передаёт её в `awg syncconf` (булевы опции нормализуются по правилам `config_get_bool`), а также запускает и останавливает `amneziawg_watchdog` при `watchdog=1` и endpoint-имени у пира. AWG-опции интерфейса он не валидирует; поля пира проверяются как в master `wireguard.uc` (ключи, порт и разрешение endpoint, `PersistentKeepalive`), причём `PersistentKeepalive` дополнительно принимает диапазон `N-M`, как требует AWG 3.1; некорректное поле пропускается с записью в лог. Проверки AWG-параметров остаются в LuCI (полный контракт для пользователя); при применении часть проверок выполняют `amneziawg-tools` и ядро, а отсутствующие или ослабленные проверки перечислены в `VALIDATION.md`. Первые три изменения для upstream в `amneziawg-tools` (планируются отдельным PR): исправление overflow в `parse_uint16`, проверка `Jmin <= Jmax` и проверка, что при заданном `HeaderProtectionKey` все `S1`-`S4` заданы и не меньше 12. `awg syncconf` не сбрасывает параметры, которые не были переданы, поэтому очистка поля в LuCI может не изменить значение в ядре до пересоздания интерфейса.

Watchdog сохраняет формулу OpenWrt master: если включена проверка handshake,
не отключены host routes и последний handshake ненулевой, интерфейс
перезапускается при простое больше `max(180, 120 + keepalive)` секунд.
Для диапазона AWG `N-M` используется верхняя граница `M`; выключенный
или некорректный keepalive не запускает эту проверку. Обычная DNS-проверка
продолжает работать независимо от проверки handshake.

## Для кого этот проект

Проект подходит, если нужно:

- собирать AmneziaWG под конкретные OpenWrt targets;
- получать воспроизводимые `.apk` через OpenWrt SDK;
- иметь LuCI интеграцию для AmneziaWG;
- обновлять userspace и LuCI часть от свежей WireGuard базы;
- использовать проект как dev-friendly пакетную базу, а не только как набор готовых бинарников.

## Не цели проекта

Проект не пытается:

- поддерживать старые OpenWrt версии с `.ipk` и opkg;
- быть универсальным установщиком для всех возможных прошивок;
- автоматически править firewall, routing policy и пользовательскую конфигурацию роутера;
- хранить большой ручной форк LuCI/WireGuard без связи с upstream.

## Краткая памятка

Этот репозиторий - пакетная база AmneziaWG для OpenWrt master (`SNAPSHOT`):

- `kmod-amneziawg` - модуль ядра;
- `amneziawg-tools` - userspace и netifd интеграция;
- `luci-proto-amneziawg` - LuCI UI;
- `generate.py` - генератор пакетов из ванильной WireGuard/OpenWrt базы;
- `openwrt-build.env` - параметры пакетов для общей CI-инфраструктуры;
- [openwrt-package-ci](https://github.com/karen07/openwrt-package-ci) - общий SDK build helper, matrix generator и reusable workflow.

## Лицензия

Проектные скрипты этого репозитория распространяются под GNU Affero General Public License v3.0. Подробности см. в файле [LICENSE](LICENSE). Файлы, полученные из OpenWrt, LuCI и других upstream-проектов, сохраняют соответствующие upstream copyright и license notices.

Иконки протокола (`assets/amneziawg.svg`, `assets/amneziawg_disabled.svg`): знак AmneziaWG взят из [amnezia-vpn/amnezia-openwrt-luci](https://github.com/amnezia-vpn/amnezia-openwrt-luci) (коммит `eb7ace52343e960a4710b43771aa8d91d512c0db`, файл `protocols/luci-proto-amneziawg/htdocs/luci-static/resources/icons/amneziawg.svg`); `amneziawg_disabled.svg` - монохромная (белый силуэт) адаптация того же ассета. Репозиторий-источник распространяется под Apache-2.0; логотип AmneziaWG - товарный знак AmneziaVPN, и лицензия Apache-2.0 не предоставляет прав на использование товарного знака.
