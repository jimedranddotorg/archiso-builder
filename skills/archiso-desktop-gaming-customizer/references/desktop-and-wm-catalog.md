# Desktop, WM, Kernel, Display Manager & Flag Catalog

## Kernels (`--kernel=`)

| Flag | Package | Availability |
| --- | --- | --- |
| `linux` | `linux` | Vanilla Arch default; also selectable on CachyOS |
| `lts` | `linux-lts` | Vanilla Arch `[core]` / CachyOS |
| `zen` | `linux-zen` | Vanilla Arch `[extra]` / CachyOS |
| `hardened` | `linux-hardened` | Vanilla Arch `[extra]` / CachyOS |
| `cachyos` | `linux-cachyos` | CachyOS default; auto-enables `[cachyos]` below `[multilib]` on Vanilla Arch |
| `cachyos-lts` | `linux-cachyos-lts` | CachyOS / Vanilla Arch opt-in |
| `cachyos-bore` | `linux-cachyos-bore` | CachyOS / Vanilla Arch opt-in |
| `cachyos-bmq` | `linux-cachyos-bmq` | CachyOS / Vanilla Arch opt-in |
| `cachyos-deckify` | `linux-cachyos-deckify` | CachyOS Gaming default / Vanilla Arch opt-in |

## Official Arch Desktop Environments (`--desktop=`)

`kde-plasma` (`--kde=minimal|standard|full`), `gnome` (`--gnome-extra`), `gnome-flashback`, `cosmic`, `xfce`, `cinnamon`, `budgie`, `mate` (`--mate-extras`), `lxqt`, `lxde`, `deepin`, `pantheon`, `enlightenment`, `ukui`, `phosh`, `sugar`.

## Official Arch Wayland Compositors & X11 Window Managers (`--desktop=`)

- **Wayland**: `hyprland`, `sway`, `niri`, `river`, `wayfire`, `labwc`, `weston`, `cage`, `mangowm`
- **X11**: `i3`, `bspwm`, `awesome`, `qtile`, `openbox`, `fluxbox`, `icewm`, `jwm`, `windowmaker`, `fvwm3`, `herbstluftwm`, `xmonad`

## Unofficial AUR DEs & WMs (`--desktop=`, built via `paru`)

- **AUR DEs**: `cutefish`, `lumina`, `cde`, `sonicde`, `paperde`, `thedesk`, `orbitiny`
- **AUR WMs / Compositors**: `swayfx`, `dwl`, `dwm`, `miracle-wm`, `pinnacle-comp`, `leftwm`, `spectrwm`, `berry`, `cwm`, `afterstep`, `windowlab`

## Display Managers (`--display-manager=`)

`auto` (default per DE/WM), `sddm`, `gdm`, `lightdm`, `cosmic-greeter`, `plasma-login-manager`, `greetd` (+ `greetd-tuigreet`), `ly`, `lemurs`, `emptty`, `lxdm`, `none`.
