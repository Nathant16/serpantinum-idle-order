# Idle action order

[Russian instructions](README.ru.md)

A plugin for [Serpantinum](https://github.com/ilyamiro/serpantinum) that
reorders the built-in idle pipeline to:

**Lock Session → Dim Screen → Display Off (DPMS) → System Suspend**

It updates both the **Settings → Idle** action list and the actual runtime
pipeline, so the lock screen comes first, then dimming, then DPMS and finally
suspend.

![Idle action order](preview.png)

## What it does

- Shows the Idle timeout cards in the order **Lock Session**, **Dim Screen**,
  **Display Off (DPMS)**, **System Suspend** (custom actions stay after the
  built-in ones). The order notice and the “excluded” badges follow that same
  order.
- Enforces the pipeline rule **Lock < Dim < DPMS < Suspend** at runtime. An
  enabled action whose timeout violates the order is excluded, just like the
  stock pipeline excludes invalid actions.
- On first start, if the idle settings still use the old order
  (`dim.timeout < lock.timeout`), it swaps the Lock and Dim timeout values once
  so the stock `120s → 300s` (or your configured pair) becomes
  `Lock 120s → Dim 300s`. Later edits are never overwritten; they are validated
  against the new order.
- Makes **Dim Screen** work after the session is locked. The stock dim overlay
  sits behind the Wayland session-lock surface, so the plugin dims the screen
  through Serpantinum's brightness backend (backlight/DDC) while locked and
  restores the previous brightness when you wake/unlock or when another idle
  action takes over. If no brightness backend is available it still runs the
  action's commands, but the locked screen cannot be dimmed physically.

The plugin patches the running Idle service and the Idle settings tab at
runtime. It does not edit Serpantinum files. Disabling the plugin restores the
stock Dim → Lock → DPMS → Suspend order and validation in the Idle tab, but
Serpantinum's Idle service keeps the patched action list until the shell is
restarted — restart Serpantinum after disabling the plugin. The one-time
swapped Lock/Dim timeout values stay in the settings; check the Idle timeouts
after restarting.

## Requirements

- Serpantinum **2.8.0** or newer with plugin API 1.
- No extra programs or network access. Brightness dimming after lock needs a
  working Serpantinum brightness backend (backlight or DDC).

## Install

From the repository (unchecked):

```sh
serpantinum plugin install Nathant16/serpantinum-idle-order
```

For local development:

```sh
git clone https://github.com/Nathant16/serpantinum-idle-order.git
cd serpantinum-idle-order
serpantinum plugin validate .
serpantinum plugin link .
```

## Permissions

- `shell-settings` — required: reads the idle settings and, once on first
  start, writes the swapped Lock/Dim timeout values when migrating from the old
  order. Without this permission the plugin leaves the Idle service and tab
  untouched.

## How it works

- `Main.qml` finds the running Idle service through `ShellRouter`, wraps the
  built-in action handlers with the new validation and lock-aware Dim logic,
  and serves the reordered action list to the Idle service.
- It follows the Idle settings tab when it is loaded, reorders its action list,
  patches the order notice and updates each card's validity badge for the new
  order.
- Without the `shell-settings` permission the plugin does nothing to the Idle
  service or tab, so the user's idle settings keep working unchanged.
- After disabling the plugin, restart the shell to restore the stock Idle
  action bindings; a notification reminds you and the README notes that the
  swapped Lock/Dim timeouts remain.

## Credits and license

- Plugin code: Copyright (C) 2026 Nathant.
- Built for Serpantinum, Copyright (C) 2026 Illia Miroshnichenko.

Licensed under the **GNU Affero General Public License version 3 or later**
(`AGPL-3.0-or-later`). See [LICENSE](LICENSE).
