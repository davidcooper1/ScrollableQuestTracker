# Scrollable Quest Tracker (v0.7.0)

Makes the default Objective Tracker's tracked-quest list **scrollable** within Blizzard's own **Height** setting. All settings live in Edit Mode, on the Objective Tracker's own settings panel.

Supported clients: **WoW Forever** (1.60.x) and **Retail** (12.1.x). One download works in both.

## Install

1. Copy the `ScrollableQuestTracker` folder into `World of Warcraft\<game folder>\Interface\AddOns\`, where the game folder is `_forever_` for WoW Forever or `_retail_` for retail.
2. The `.toc` lists Interface `16001` (WoW Forever) and `120107` (retail 12.1.7). If a patch makes the game list the addon as out of date, run `/dump select(4, GetBuildInfo())` in-game and add that number to the `## Interface:` line (or tick "Load out of date AddOns").
3. `/reload`

## Using it

The addon works straight away, with the tracker in its default spot under the minimap or anywhere you've moved it. It's on by default.

1. To change settings, open Edit Mode and click the Objective Tracker.
   - **Height** (Blizzard's own slider, 400–1000): the tallest the whole tracker (header included) gets. Anything that doesn't fit scrolls. It's saved with each Edit Mode layout. Blizzard only shows it once the tracker has been moved; in the default spot under the minimap, the tracker uses the space Blizzard gives it there.

   The addon's rows appear under Blizzard's settings:
   - **Scrollable Tracker**: turns the feature on or off.
   - **Always Show Scroll Bar**: keeps the bar visible whenever there's something to scroll. When it's off, the bar fades in while you scroll, drag it or hover over it, then fades out.
   - **Style**: how the tracker looks.
     - **Blizzard**: the default tracker look.
     - **Dark** (default): a dark, bevelled look in the spirit of the Masque: Caith button skin. It adds a charcoal border with black edges around the tracker (scroll bar included), darker grey header banners, a black background, and a flat dark scroll bar.
     - **Masque**: the same as Dark, except the border comes from a Masque skin. Pick the skin in Masque's options under **Scrollable Quest Tracker → Tracker Border**, as you would for any other Masque group. The skin's button frame is stretched around the tracker at the same thickness it has on a button. With rounded skins, the background follows the skin's shape. This option needs [Masque](https://www.curseforge.com/wow/addons/masque) and is greyed out without it. If the group is disabled in Masque, or the chosen skin has no frame (such as Dream or Zoomed), the Dark border is used instead.
   - **Background**: how opaque the black background behind the tracker is (default 60%). For the Dark and Masque styles, it replaces Blizzard's Opacity slider.
2. Leave Edit Mode. When your tracked quests don't fit, scroll the mouse wheel over the tracker.

When everything fits, the tracker looks and acts exactly like the default one. The mouse wheel only gets taken over when there's something to scroll, so camera zoom still works over a short tracker.

## Notes and limits

- The addon's own settings are account-wide and save as soon as you change them. They aren't part of Edit Mode layouts, so **Revert Changes** and switching layouts don't affect them. Blizzard's Height setting is per layout, as usual.
- In Edit Mode the tracker's selection box covers the scroll bar, and with Dark or Masque the border too, so frames snap beside what you actually see instead of underneath it.
- In Edit Mode the tracker looks the same as while playing: the full list, cut off at the Height setting, with the scroll bar. While you hold the mouse on it to drag it, it briefly switches to Blizzard's own size and saved position, so the position Edit Mode saves is the same as without this addon.
- In the default position Blizzard's frame manager keeps placing the tracker as usual; the addon only controls its height. If you've moved the tracker and it was saved anchored by its bottom or center, the addon pins it by its top (same corner and offsets as the saved anchor, just moved to the top edge) while you're playing, so growing content doesn't push it upward. The saved Edit Mode anchor is never changed, and it's put back while you drag the tracker in Edit Mode or when you turn the feature off. Whenever Edit Mode re-applies a layout (switching layouts, including from another addon, or resetting the position), or the UI scale or screen size changes, the addon picks up the new position right away.

## How it works (for maintenance)

- `Masque.lua` (optional) registers the Masque group and reads the chosen skin's button frame (`Normal` layer, or `Border` if the skin hides `Normal`). It provides the texture or atlas, texture coordinates, colour and size. `Skin.lua` cuts that into four corners and four stretched edges around the tracker. Each corner covers the part of the frame outside the button's edge plus a quarter of the button, so a skin's curved corners always stay whole.
- `Compat.lua` holds the choices that can differ between clients, with notes on how the two clients' interface code compares. Since retail 12.1.7 the tracker code is identical in both.
- `Core.lua` post-hooks the method that ends every tracker layout pass, including the deferred "dirty" updates. That's `UpdateHeaderPosition()`, or `Show()` on older retail builds that don't have it. It also hooks `ObjectiveTrackerFrame:UpdateHeight()`. `Skin.lua` runs from the same layout hook through `ns.RegisterLayoutCallback`.
- It makes the tracker frame tall enough that Blizzard never truncates the quest list. It moves the tracker's modules into a `ScrollFrame` below the header and limits that frame to Blizzard's Height setting (`editModeHeight`, read-only), or to the default position's space. It also ends the background (`NineSlice`) at the bottom of that visible area and shrinks the clamp-to-screen rectangle to match.
- The scroll bar is Blizzard's `MinimalScrollBar` template. `Skin.lua` restyles it, and draws the tracker border and background, using flat colour textures, so no art files are shipped. The border is sized in physical pixels, so it stays crisp at any UI scale.
- **Taint:** quest item buttons in the tracker call a protected function, so the addon never replaces or calls Blizzard's tracker or Edit Mode Lua functions and never writes fields onto Blizzard frames. It only uses `hooksecurefunc`, reads values, and calls C widget methods (`SetHeight`, `SetPoint`, `SetParent`, `SetClampRectInsets`, and Edit Mode's saved `SetPointBase` / `ClearAllPointsBase`). If you ever see "blocked from an action" errors that point at this addon, that rule has been broken somewhere.

## Releasing

Work happens on `dev`; `main` only changes when a release is ready.

1. Bump `## Version:` in `ScrollableQuestTracker.toc` on `dev`.
2. Merge `dev` into `main`.
3. The **Draft release** workflow (`.github/workflows/draft-release.yml`) runs on every push to `main`. If there's no tag or release for `v<version>` yet, it creates a **draft** release for that commit. The notes list the commits since the previous tag, followed by GitHub's generated notes.
4. On GitHub, open **Releases**, review or edit the draft, and click **Publish release**. Publishing creates the tag, and CurseForge builds from the tag.

Pushing to `main` without bumping the version doesn't create anything. The workflow can also be run by hand from the Actions tab.

## Icon

`Media/Icon.tga` (64×64) is the in-game icon in the AddOns list. `Media/Icon.png` (512×512) is the same picture for CurseForge and other listings.

## License

MIT. See [LICENSE](LICENSE).
