# Coming from ipa-install-on-mac

The `ipa-install-on-mac` repository is retired and Eider replaces it. Eider
needs no Xcode or Command Line Tools to install an app, and adds sources,
updates and a Mac app.

## Commands

| `ipa-install-on-mac` | `eider` |
| --- | --- |
| `ipa-install-on-mac App.ipa` | `eider install App.ipa` |
| `--dest DIR` | `eider install --dest DIR` |
| `--open` | `eider open <bundle-id>` after installing |
| `--force` | `eider install --force` |
| `--no-keychain` | `eider install --no-keychain` |
| `--reset` | `eider install --reset` |
| `--mac-idiom` | `eider install --mac-idiom` |
| `--scaled` (the default) | `eider install --interface-size 77`; Eider's default is `auto` |
| `--dylib FILE.dylib` | `eider install --dylib FILE.dylib` |
| `--help` | `eider help install` |
| `install.sh` | Install Eider as the [README](../README.md#install) describes |

## No equivalent in Eider

- `--playtools` (game controls and resolution) and the options that imply it:
  `--resolution`, `--aspect`, `--map`, `--drag`, `--joystick`, `--mouse-look`,
  `--keymap` and `--set`.
- `--configure`, which changed those settings for an installed app. To change
  only how large an app draws, use `eider scale`.
- `--keep`, which kept the temporary work directory.
- `--dylib` with a `.c` or `.m` source file. Eider takes a prebuilt `.dylib`, so
  build it for Mac Catalyst yourself first.

## Apps the script already installed

Eider does not list them, because they are not in its library. To bring one in,
install its `.ipa` again with `--force`:

```
eider install App.ipa --force
```

`--force` is needed because Eider did not install the existing copy. That copy
goes to the Trash. The app's data in `~/Library/Containers/<bundle id>` is left
in place unless you also pass `--reset`, and Eider's keychain helper reads the
same file the script's did. Whether a particular app stays signed in has not
been tested.

An app installed with `--playtools` loses its game controls when reinstalled,
and its logins, which PlayTools kept elsewhere, do not come across. Keep using
[`legacy/`](../legacy/README.md) for such apps.
