<p align="center"><img src="boot/opencore/Docs/Images/banner.png" alt="HackiOS OpenCore" width="100%"></p>

# HackiOS UEFI

A UEFI for Android phones. The phone's own bootloader starts it like any boot image, and from there it starts
[HackiOS](https://github.com/oosexgang/hackios-xnu-kernel), Apple's open XNU kernel on phones that Apple never made.

You do not port it to a phone. Flash one ZIP in TWRP and it looks at the phone it is on: the screen, the memory, the USB
controller, how the boot image is put together. From that it builds the UEFI right there, with no computer.

По-русски: [ниже](#по-русски).

## Download

Take it from [Releases](https://github.com/oosexgang/xnu-uefi/releases).

| File | What it does |
| --- | --- |
| `Darwin-OpenCore-TWRP.zip` | Makes the UEFI and leaves it on the phone's storage as `UEFI-NAME.img`. **Writes no partition.** Start here. |
| `Darwin-OpenCore-TWRP-install.zip` | Does the same, then puts the UEFI in the recovery's place. A copy of the partition is made first. |

## Try it

1. Unlock the bootloader and have a custom recovery (TWRP, OrangeFox).
2. Flash `Darwin-OpenCore-TWRP.zip`. The result is beside the ZIP, in `Darwin-OpenCore/NAME/`.
3. Copy `UEFI-NAME.img` to a computer, restart the phone into fastboot, and:

```sh
fastboot boot UEFI-NAME.img
```

It runs from memory. Hold the power key for about 15 seconds and Android is back, as if nothing happened.

Only when that works, think about the `-install` ZIP, and read [what it writes and how to undo it](boot/opencore/Docs/TWRP.md#in-the-recoverys-place)
before you flash it.

## What works

| | |
| --- | --- |
| Phones the UEFI has come up on | POCO X5 Pro (Snapdragon 778G) and a phone with MediaTek's MT6762 |
| adb in the UEFI | works on the POCO X5 Pro, and with `fastboot boot` on a Xiaomi 15 Pro (SM8750; USB 2, left as the bootloader's eUSB2 repeater set it). The driver for MediaTek's USB is written, but no phone has confirmed it yet |
| iOS 27.2 from memory, through this UEFI | POCO X5 Pro: the home screen, touch, the GPU. Wi-Fi sees networks, nobody has joined one yet |
| Processors iOS can run on | Snapdragon 845 and newer. The UEFI itself starts on older ones and on MediaTek |

There is no iOS in the ZIPs and there will not be: you make the image from your own IPSW, see [iOS.md](boot/opencore/Docs/iOS.md).

Xiaomi 15 Pro (SM8750) has its USB 2 driver written and **confirmed on a phone with `fastboot boot` and from `recovery`
boot** (2026-12-19: `adb` works, the host sees `18d1:d001`). `OcUsbLib.py` and OpenDuet's `Sm8750Usb.h` bring up the GCC
USB30 clocks, TCSRCC's USB2 reference clock, the M31 eUSB2 PHY and the DWC3 wrapper for USB 2 device mode, and `opencore`
says so when it reads the phone. The board's eUSB2 repeater (PMIH010x over SPMI) is read through the SPMI PMIC arbiter and
enabled and tuned by OpenDuet only when it is not already up (a recipe without the SPMI block leaves it to the bootloader).
Its five USB PMIC LDOs are voted up over RPMh (cmd-db -> `drv@2` TCS) before the PHY and the repeater. On a Xiaomi 15 Pro
the SPMI read path and the RPMh LDO votes are confirmed (the repeater is found already up and nothing is written); the
enable-and-tune branch is host-tested only. Its `recovery` has no kernel of its own (GKI: started with `boot`'s kernel), so
the install ZIP puts the UEFI into `boot` beside Android (OpenPick reads `bootmonitor.bootmode=normal|recovery`) rather
than into recovery; that is confirmed on the phone for both Android normal boot and VolUp+Power recovery into the UEFI.
USB 3, RPMh CX/interconnect votes, Type-C role switching and the failure rollback on a phone are not verified.

## adb, with no Android

Plug the cable in while the UEFI is on the screen:

```sh
adb shell info                          # the processor and the screen
adb shell log                           # what was said since the start: send this when something breaks
adb shell partitions
adb exec-out read boot_a > boot_a.img   # a partition, read only
```

It can also take a system into memory and start it from there. The whole list is in [TWRP.md](boot/opencore/Docs/TWRP.md#the-uefi-over-adb).

## It did not start?

Open an issue with the phone's model and the `REPORT.md` the ZIP left beside the image. A photo of the screen helps. Do
not attach the `dump/` folder: your phone's serial numbers are in it.

## Build it

You need Python 3.12 and LLVM (`clang`, `lld`).

```sh
arch/arm64/boot/build.sh                # the loader
cd boot/opencore && ./opencore          # asks for a phone and goes step by step
python3 tools/opencore-kit.py --help    # the ZIPs
```

| Path | What |
| --- | --- |
| `boot/opencore/Platform/OpenDuet/` | the UEFI |
| `arch/arm64/boot/` | the loader the UEFI starts, and `dts/`, a folder for each phone |
| `boot/opencore/` | `./opencore`, the tool that makes both for a phone, and its [documentation](boot/opencore/Docs/Configuration.md) |
| `tools/ios/` | iOS from your own IPSW, sent to the phone's memory |

The kernel, the drivers and the GPU engine are in [hackios-xnu-kernel](https://github.com/oosexgang/hackios-xnu-kernel).

Want to add a phone? [AddingYourPhone.md](boot/opencore/Docs/AddingYourPhone.md), then [CONTRIBUTING.md](CONTRIBUTING.md).
Want to talk? https://t.me/+IyKi1Hx3vdRlMTRi

## По-русски

UEFI для Android-телефонов. Его запускает родной загрузчик телефона, как обычный boot-образ, а он уже запускает
[HackiOS](https://github.com/oosexgang/hackios-xnu-kernel).

Портировать ничего не надо: прошиваете ZIP в TWRP, он сам смотрит, что за телефон, и собирает UEFI прямо на нём.

1. Скачайте `Darwin-OpenCore-TWRP.zip` из [релизов](https://github.com/oosexgang/xnu-uefi/releases) и прошейте в TWRP. Разделы он не трогает.
2. Скопируйте на компьютер `UEFI-ИМЯ.img` из папки `Darwin-OpenCore/ИМЯ/` рядом с ZIP.
3. Перезагрузите телефон в fastboot и выполните `fastboot boot UEFI-ИМЯ.img`.

Всё работает из памяти: подержите питание около 15 секунд, и вернётся Android. Второй ZIP, с `-install` в названии, ставит UEFI на место
рекавери. Сначала проверьте первый и прочитайте [TWRP.ru.md](boot/opencore/Docs/TWRP.ru.md).

Не запустилось? Откройте issue, приложите `REPORT.md` и фото экрана. Папку `dump/` не выкладывайте, там серийные номера телефона.

## Licence

The loader is under the APSL 2.0, most of the rest under MIT; [NOTICE.md](NOTICE.md) says which is which. Apple has nothing to do with this
project. There are no Apple files here, so please do not send any. No warranty: it is your phone, keep a copy of `boot`.
