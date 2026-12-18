# BadRotations

BadRotations (BR) is a free, open-source combat rotation addon for World of Warcraft. It reads the fight
around you (enemies, your group's health, your cooldowns and resources) and casts your class's rotation for
you. Movement stays with you: BR never moves or turns your character on its own.

BR needs a **Lua unlocker** to run. [Setting up BR with your unlocker](3rd%20Party%20Files/README.md)
explains how, step by step.

## Game versions

BR is not tied to one version of WoW. Each client gets a thin layer under `Expansions/` with its spell
lists and game rules. Adding a version means adding that layer, not changing BR itself. Profiles are
written for one game version, and BR offers only the profiles made for the client you are playing.

The [profile list](#profiles) below shows which game versions currently have profiles.

## Installing

1. Download BR with the green **Code → Download ZIP** button above (or clone it with git) and name the
   folder exactly `BadRotations`. A ZIP extracts as `BadRotations-master`, so rename it.
2. **Icons and fonts:** copy the `Media` folder from `3rd Party Files` into your game's `Interface\AddOns`
   folder, so you have `World of Warcraft\<game version>\Interface\AddOns\Media`. WoW only loads images and
   fonts from its own `Interface` folder. Without this step BR's windows have no icons and use the game's
   default font. When an update changes the `Media` folder, copy it again.
3. Set up your unlocker to load BR: [Setting up BR with your unlocker](3rd%20Party%20Files/README.md) has
   the steps for each one BR supports.
4. Log in. The BR button appears on your minimap.

**Updating:** pull with git, or extract the new ZIP over your `BadRotations` folder. Don't delete the
folder to install a fresh copy: your settings (`Settings/`) and logs (`Logs/`) are inside it.

## Using BR

- **Minimap button:** left-click opens Bot Options, right-click the profile window (choose the rotation,
  Base Options, Rotation Options). Shift+left-click shows or hides the toggle bar. Alt+Shift drags the
  button.
- **Toggle bar:** buttons for the things you switch often in play: on/off, AoE, cooldowns, defensives,
  interrupts and whatever else the profile adds. Hover over a button to see what each state does.
- **Options:** *Bot Options* (BR itself, per character), *Base Options* (shared features such as
  racials, trinkets and healthstones, per character and spec) and the profile's own *Rotation Options*.
  Settings are saved under `Settings/`, separately for each game version.
- **Chat commands:** `/br` turns BR on or off, and `/br help` lists the rest. Some useful ones:

  | Command | What it does |
  |---------|--------------|
  | `/br why <spell>` | Says why BR last refused to cast a spell |
  | `/br target` | Shows which enemy BR is focusing on and why |
  | `/br log` | Shows BR's recent chat lines in a window you can copy from |
  | `/br pause toggle` | Pauses or resumes BR |

## Common problems

- **BR doesn't load at all:** check the folder is called exactly `BadRotations` (not
  `BadRotations-master`) and is where your unlocker expects it.
- **No icons, or the game's default font in BR's windows:** copy the `Media` folder (Installing, step 2).
- **"no rotation for spec ... on ..." in chat:** there's no profile for your spec on this game version
  yet. The [profile list](#profiles) shows what there is.
- **A spell is never cast:** `/br why <spell>` says why BR last refused it.
- **Lua errors:** they're in `BadRotations/Logs/Errors.log`. Report them as below.

## Reporting problems

Open an [issue](https://github.com/CuteOne/BadRotations/issues) or ask on
[Discord](https://discord.gg/VE7V7Mz). Say what went wrong and roughly when, and attach `Session.log` and
`Errors.log` from `BadRotations/Logs/` (or zip the whole folder). The logs usually show the cause without
you having to make it happen again.

BR writes what it does to these plain text files while you play. **Nothing is ever sent anywhere.** The
files stay on your computer until you choose to share them, and other players' names in them are
replaced. You can switch them off under *Bot Options → Debug Options → Write Log Files*.
[Logs/README.md](Logs/README.md) explains each file.

## Writing a profile

A profile is one Lua file in `Rotations/<Class>/<Spec>/`. It registers itself, so dropping a new file in is
enough for BR to find it. No coding experience is needed to start.

- **[Writing a profile](Rotations/Writing%20a%20profile.md)** walks through it step by step, from the
  little Lua you need to trying it in game.
- Start from [`Rotations/sample rotation.lua`](Rotations/sample%20rotation.lua).
- The profile API is documented at **<https://cuteone.github.io/BadRotations/>**, generated from the
  `System/API` source.
- `Types/` gives editors that use the Lua language server (such as VS Code with sumneko Lua) completion for
  the whole profile API.
- [AGENTS.md](AGENTS.md) describes how BR is put together and the conventions profiles follow.

Pull requests are welcome.

## Profiles

Generated from each profile's `registerRotation` table whenever a profile changes. Starter profiles cover
the levels before you pick a specialization.

<!-- rotations -->

### Retail

<table>
<tr><th>Class</th><th>Spec</th><th>Rotation</th><th>Author</th><th>Last updated</th></tr>
<tr><th rowspan="2">Death Knight</th><td>Blood</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="3">Demon Hunter</th><td>Havoc</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Vengeance</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="2">Druid</th><td>Feral</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-17</td></tr>
<tr><td>Starter</td><td>Initial Druid</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="2">Evoker</th><td>Devastation</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-01</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-01</td></tr>
<tr><th rowspan="2">Hunter</th><td>Marksmanship</td><td>CuteOne</td><td>CuteOne</td><td>2026-10-29</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="2">Paladin</th><td>Retribution</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-01</td></tr>
<tr><th>Priest</th><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th>Rogue</th><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-10-29</td></tr>
<tr><th>Warlock</th><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th>Warrior</th><td>Fury</td><td>CuteOne</td><td>CuteOne</td><td>2026-10-29</td></tr>
</table>

### Mists of Pandaria Classic

<table>
<tr><th>Class</th><th>Spec</th><th>Rotation</th><th>Author</th><th>Last updated</th></tr>
<tr><th>Death Knight</th><td>Frost</td><td>CuteOne</td><td>CuteOne</td><td>2026-10-29</td></tr>
<tr><th rowspan="2">Druid</th><td>Feral</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-17</td></tr>
<tr><td>Starter</td><td>Initial Druid</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th>Mage</th><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-10-29</td></tr>
<tr><th rowspan="2">Monk</th><td>Windwalker</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="2">Paladin</th><td>Retribution</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-01</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-10-29</td></tr>
<tr><th>Rogue</th><td>Subtlety</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="2">Shaman</th><td>Enhancement</td><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-01</td></tr>
<tr><th rowspan="2">Warrior</th><td>Arms</td><td>CuteOne</td><td>CuteOne</td><td>2026-10-29</td></tr>
<tr><td>Starter</td><td>Initial</td><td>CuteOne</td><td>2026-11-25</td></tr>
</table>

### Burning Crusade Classic

<table>
<tr><th>Class</th><th>Rotation</th><th>Author</th><th>Last updated</th></tr>
<tr><th rowspan="2">Druid</th><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Claude</td><td>Claude</td><td>2026-11-25</td></tr>
<tr><th>Hunter</th><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th rowspan="2">Shaman</th><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><td>Earthcaller</td><td>Earthcaller</td><td>2026-11-25</td></tr>
</table>

### Classic Era

<table>
<tr><th>Class</th><th>Rotation</th><th>Author</th><th>Last updated</th></tr>
<tr><th>Druid</th><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
<tr><th>Hunter</th><td>CuteOne</td><td>CuteOne</td><td>2026-11-25</td></tr>
</table>

### World of Warcraft Forever

<table>
<tr><th>Class</th><th>Rotation</th><th>Author</th><th>Last updated</th></tr>
<tr><th>Druid</th><td>CuteOne</td><td>CuteOne</td><td>2026-12-06</td></tr>
<tr><th rowspan="2">Warrior</th><td>Claude</td><td>Claude</td><td>2026-12-18</td></tr>
<tr><td>Crono Protection Forever</td><td>Crono</td><td>2026-11-18</td></tr>
</table>

<!-- /rotations -->

## License

BadRotations is maintained by CuteOne, with contributions from everyone in the commit history. It is
released under the [GNU General Public License v3.0](LICENSE). If you build on it, please credit
BadRotations and link back to this repository.
