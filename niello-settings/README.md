# Niello Settings

Change Niello-specific settings from Noctalia. The plugin manages
two three-state settings — the **sudo method** (privilege
escalation: sudo and polkit) and the **login method** (greeter login
and screen unlock) — each `none` / `password` / `duo`. It is a thin
front end over the `niello-settings` CLI: the service entry runs the
CLI, and the panel shows what it reports. The plugin itself never
edits anything.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/niello-settings` |
| Entries | Widget: `status`; panel: `control`; service: `engine` |

## Requirements

Install `niello-settings` on `PATH` (on Niello it ships via Homebrew:
`brew install akinus21/tap/niello-settings`; niello-init ensures it).
Without it the panel only reports the CLI as missing. Applying a
change also requires a working polkit agent, because the CLI
self-elevates through `pkexec` (with the sudo method set to `none`
there is nothing left to prompt).

## Usage

Open the panel:

```sh
noctalia msg panel-toggle akinus/niello-settings:control
```

The panel shows the **live system state** of both settings — the
ground truth from `niello-settings sudo status`,
`niello-settings login status` and `niello-settings duo provisioned`
— which is not the same thing as the declared preferences in
Settings (see below). Each section's **None** / **Password** /
**Duo Push** buttons apply a method immediately through the engine
service. The panel also reports the awkward states honestly:

- `not-installed` — the managed pam_duo line is absent from the
  setting's PAM files (Duo was never wired on this system), so
  duo/password cannot be switched. `none` still works: passwordless
  sudo needs no Duo wiring, and autologin only edits greetd's config.
- `mixed` — the setting's files disagree; applying any method
  rewrites everything consistently.
- Duo selected but **not provisioned** — only the placeholder Duo
  config is present, so pushes cannot be sent and authentication
  falls back to the password until real keys are provisioned in
  `/etc/duo/pam_duo.conf`.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `sudo_method` | `select` | `duo` | The declared preference for privilege escalation, edited in Settings → Plugins → Niello Settings. `none` = passwordless (NOPASSWD sudoers drop-in + polkit rule); `duo` = Duo Push primary with password fallback; `password` = the stock password stack only. When it changes, the engine service applies it through the CLI. |
| `login_method` | `select` | `duo` | The declared preference for greeter login and screen unlock. `none` = autologin (the greeter is skipped at boot); `duo` = Duo Push primary with password fallback; `password` = the stock password stack only. When it changes, the engine service applies it through the CLI. |

The service baselines both values at startup and only follows
changes, so editing a setting while the shell is stopped takes
effect at the next change, not at startup.

## Notes

- **Unlock follows the login setting:** Noctalia's lock screen
  authenticates against the `login` PAM service, so the CLI switches
  `/etc/pam.d/greetd` and `/etc/pam.d/login` together — whatever the
  login method is, unlocking uses it too. The one exception is
  `none`: autologin only skips the boot-time greeter and does not
  rewire PAM, so a later screen lock still authenticates against the
  login stack as wired.
- **Autologin and the keyring:** with `login_method = none` the
  greeter never asks for a password, so the login keyring is not
  unlocked at login. niello-init offers a once-per-session keyring
  unlock prompt in that state; dismissing it leaves the keyring
  locked.
- **Elevation:** applying a change edits files under `/etc`
  (PAM files, a sudoers drop-in, a polkit rule, greetd's config),
  which needs root. The CLI self-elevates through `pkexec`, so
  applying a change — from the Settings dropdowns or from the
  panel — raises a polkit prompt. The plugin and the service always
  run unprivileged.
- **Files changed:** for `duo`/`password` the CLI comments or
  uncomments one managed line (`auth sufficient pam_duo.so
  conf=/etc/duo/pam_duo.conf`, marker `# niello-settings: `) in the
  setting's PAM files, all-or-nothing, and verifies the result. For
  `sudo none` it installs `/etc/sudoers.d/niello-settings` (0440,
  visudo-validated) and `/etc/polkit-1/rules.d/49-niello-settings.rules`;
  switching away removes them. For `login none` it adds an
  `[initial_session]` to `/etc/greetd/config.toml`; switching away
  removes the section. Nothing else is touched.
- The CLI works standalone too: `niello-settings sudo status | none
  | password | duo`, `niello-settings login status | none |
  password | duo`, `niello-settings duo provisioned`.
