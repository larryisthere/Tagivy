# Changelog

This file records user-visible changes across Tagivy and earlier FileFacet releases.

## [1.0.21] - Unreleased

### Added

- Videos and folders dropped from Finder go where you drop them. Drop them onto the grid while a tag is shown, or onto a tag in the sidebar, and they get that tag; when you create tags from folders, the folder tags are created inside it. Videos already in Tagivy get the tag too. Dropping onto a manual collection, in the grid or the sidebar, adds the videos to it. With a search or filter narrowing the grid, or anywhere else such as All Videos or a smart collection, a drop just imports the videos as before. The import result names where the videos went.

- The Edit menu has Edit Filter Condition, Remove Filter Condition, and Change Match Condition, so every control in the filter bar can get a shortcut in Settings > Shortcuts. Edit Filter Condition opens the first condition's editor; choose it again to move straight to the next condition, without waiting for the editor to animate. Remove Filter Condition removes the condition whose editor is open. Change Match Condition opens the Match All Conditions / Match Any Condition menu.

### Changed

- Tab in the search list always adds the highlighted tag to the filter bar's conditions, also after the search field was closed, so you can keep building on a search. Return still starts a new search.
- Change Tag Relationship opens the menu of the first tag condition; with the menu open, its shortcut moves to the next tag condition, from left to right.
- Match All Conditions and Match Any Condition in the filter bar switch from a menu instead of a pop-over.
- When you import a folder and create tags from its folders, the folder you chose now becomes a tag too by default, so videos directly inside it are tagged as well. The import sheet and Settings explain what happens to those videos when the option is off. If you already set this option, Tagivy keeps your choice.

### Fixed

- Starting an import while another is running no longer stops the first one partway. The new import waits and starts when the running one finishes. Cancel stops the import that's running.
- An empty tag, or an empty item such as Untagged, now shows No Videos instead of No Matching Videos with a hint to change your search or filters. That hint now appears only when a search or filter is narrowing what you see.

## [1.0.20] - 2026-12-17

Tagivy 1.0.20 updates your library to a new format the first time it opens it, and going back to an earlier version isn't supported. Tagivy 1.0.19 still opens an updated library, but shows each collection as a smart collection that lists every video, and doesn't know about a video's other copies.

### Added

- A video can have more than one copy, such as the same clip on your Mac and on a backup drive. Details shows the copy Tagivy opens first as the video's path, and lists the other copies below it with whether each is there, on a disconnected drive, or can't be found. Each copy's menu shows it in Finder, makes it the one Tagivy opens first, or removes it from Tagivy without touching the file. If the first copy is gone or its drive isn't connected, Tagivy opens another copy. The grid marks videos that have more than one copy, in orange when one of them can't be found; removing that copy from Tagivy turns the mark back to normal.
- File > Find Duplicate Videos looks for videos whose files have exactly the same content, whatever their names, and lists them under Duplicate Videos in the sidebar, one group per video. Merge in a group's title, or File > Merge All Duplicates, keeps one video with every tag of the group and its files as copies; the file names and files themselves aren't changed. Edit > Undo splits merged videos back as they were. Videos whose files Tagivy hasn't read yet, such as ones only on a disconnected drive, aren't compared; the result says how many.
- Collections: File > New Collection (Command-N) makes a collection of the selected videos, or an empty one, and lets you name it in the sidebar. Add videos by dragging them onto a collection or with Add to Collection in the Video menu or the grid's shortcut menu. A collection keeps the order videos were added in, shown as Collection Order until you choose another sort. In a collection, Delete takes the selected videos out of it and Command-Delete still removes them from Tagivy; Edit > Undo puts them back in their places. A video stays in its collections when its file can't be found, and merging duplicates keeps every collection the merged videos were in. Exporting a collection to Premiere Pro, DaVinci Resolve, Final Cut Pro, or JianYing makes one bin with its videos in collection order. Collections and smart collections share the sidebar's Collections section and one set of names.
- Relink works for videos on a disconnected drive too, so you can point them at a backup. The video uses the file you choose, and keeps the original as a copy that's there again when the drive comes back.
- Unavailable Videos groups videos by the folder they were added from, such as a folder on a disconnected drive, and each group's title has a Relink… button for the whole group. The folder picker opens at the group's folder, so choosing it again also restores access to videos Tagivy can no longer open there. You can also select several unavailable videos and choose Relink… in Details, or Relink from Folder… in the shortcut menu. Then choose the folder or drive that holds them now, such as a backup drive. Tagivy finds each video by its name, size, and the folders around it, without reading the files first, and shows how many it found, how many have a different size, and how many it couldn't find before anything changes. Videos keep their tags. Tagivy then reads each relinked file in the background and unlinks any whose content turns out to be a different video.
- Search in the toolbar finds tags and places as well as filenames. Click the magnifying glass, or press Command-K or Command-F, and type: a list under the field offers the filenames that contain every word, the tags whose names match, and the library lists and collections to go to, each with how many videos it shows. The grid shows the highlighted filename or tag choice as you move through the list with the arrow keys. Return chooses it: a tag joins the filter bar's tag condition, where you can switch it to match any tag, and the words it used leave the field. Tab adds the highlighted tag the same way but keeps the search going, so you can add more tags or type words to find in filenames; Return then shows the videos. Option-Return, or a minus before a word, as in -drone, finds videos without that tag. Several words that each name a tag, such as drone sunset, are offered together as videos with all of those tags. A tag whose name has spaces in it is recognized whole; quotes keep any words together. Escape clears the words, and pressing it again returns to the videos with their selection kept. The magnifying glass opens into a search field while you use it, and stays open while words in it narrow the grid. With nothing typed, it lists your last five searches, which Clear Recent Searches removes, and the library lists and collections to go to. Saving a smart collection keeps each searched word as its own filename condition. A new search starts over: once you choose a result, the tags the previous search added leave the filter bar, even if you changed how they match; conditions you added yourself stay. The list and the grid's preview already show the results without them.
- View > Sort By and View > Group By sort and group the grid from the menu bar, with the same choices as the filter bar. Each choice and each order, such as Newest First, can get its own shortcut in Settings > Shortcuts.
- The Edit menu has Add Sort, Add Grouping, Change Tag Relationship, and Clear Search, Filters, and Sort, which do the same as those controls in the filter bar. They have no shortcut at first; give them one in Settings > Shortcuts. Change Tag Relationship opens the menu of the last tag condition. Settings is wider, and its Shortcuts pane taller, so more commands fit.
- The tag picker in a filter's editor has a search field: type to narrow the tags, use the Up and Down Arrow keys to move through them, and press Return to check or uncheck the highlighted tag. Escape clears the search, and pressing it again closes the editor.
- A Help menu opens the Tagivy website, lets you report an issue on GitHub, and has Support Tagivy, which opens the website's page on ways to support Tagivy. The About window has the same Support Tagivy link.

### Changed

- Add Filter Condition (Shift-Command-F) can be used from the keyboard all the way: Tags, Orientation, and Codec open submenus, so you choose how tags match, or which orientation or codec, in the menu itself. An orientation or codec chosen there applies at once. When a filter's editor opens, the field you type in has the keyboard, and Return closes the editor with what you typed. To reach pop-up menus and checkboxes with Tab, turn on Keyboard Navigation in System Settings > Keyboard.
- Add Sort in the filter bar opens a menu, like Add Grouping, instead of a pop-over.
- A tag condition in the filter bar switches between Tags include all, Tags include any, and Exclude tags from a menu on its first words, without opening its editor. Clicking the tag names still opens the editor.
- Large libraries open much faster. Tagivy shows your videos as soon as the library is read and checks their files in the background, updating any that went missing or offline. With about 8,000 videos the grid now appears in a fraction of a second instead of about ten seconds, and the check itself takes a few seconds instead of ten, longer on an external drive.
- Video > Add Tags is now Command-T, since Command-K opens the search. A shortcut you set for Add Tags in Settings stays as it is, and a command or tag you already gave Command-T keeps it.
- In Details > Tags, Escape clears the tag search, and pressing it again, or pressing it on a tag in the list, returns the keyboard to the videos with their selection kept.
- Clicking in the grid works as in Finder. Only a video's picture and name select it: a click in the space between pictures deselects everything or starts a selection rectangle. Clicking one of several selected videos leaves only that video selected when you release the button; dragging still carries all of them. Shift with an arrow key now grows or shrinks the same range as Shift with Page Up, Page Down, Home, or End, instead of starting over from where the selection began.

### Removed

- Restore Access, the bar that offered to check the original folders of videos Tagivy could no longer open. Tagivy still restores access by itself when a video's folder can be opened again, and Relink… in Unavailable Videos covers the rest.

### Fixed

- A video whose folder you moved to the Trash shows as can't be found, instead of as a video Tagivy has no access to.
- Searching filenames, in the toolbar or with a Filename contains condition, ignores case, accents, and full- or half-width forms in every language, as tag names already did, so cafe finds Café.mov. Before, only the letters A to Z ignored case.

## [1.0.19] - 2026-12-14

### Added

- View > Focus Sidebar (Option-Command-1) and Focus Video Grid (Option-Command-2) move the keyboard focus to that part of the window, bringing the window forward if needed. Focus Sidebar shows a hidden sidebar, and Focus Video Grid selects the first video when none is selected. Like every Tagivy command, you can give them other shortcuts in Settings > Shortcuts.
- Settings has a Shortcuts pane that lists every menu command with its default and current shortcut. Click a shortcut and press a new one; Escape cancels and Delete removes it. A shortcut that another command already uses asks whether to move it, and the standard shortcuts such as Command-Q, Command-W, and Command-C stay as they are. Each changed shortcut can be restored on its own, or all at once with Restore Defaults. The icon in the search field switches between searching by command name and searching by a shortcut you press. Tags can have shortcuts too: in the video grid, a tag's shortcut adds the tag to the selected videos, or removes it if they all have it. A shortcut without Command, Control, or Option, such as a single letter, works only while the video grid is focused.
- Window > Float on Top keeps the Tagivy window in front of other apps' windows. Tagivy remembers the choice the next time it opens.
- Settings has a General pane with an Appearance option: Automatic follows the system, or choose Light or Dark for Tagivy only. The change applies right away.
- Settings > General shows how much space the thumbnail cache uses. Show in Finder reveals the cache folder, and Clear… removes the cached thumbnails; Tagivy then creates them again from your videos. Videos on a disconnected drive or still in iCloud get their thumbnails back when they're available.
- The Color menu for tags shows each color next to its name.
- Tagivy imports MXF video, and reads MXF, MKV, and WebM through media extensions installed on your Mac. A new Formats pane in Settings shows whether each of these formats is supported and which extension adds it, then lists Apple Pro Video Formats and QuickLook Video with what each one adds. Install downloads Apple Pro Video Formats from Apple and opens Apple's installer; Get opens QuickLook Video in the App Store, with a link to its free build on GitHub, and Enable opens System Settings once it's installed. Videos that Tagivy can't read yet are still added to the library and can be tagged; they show a placeholder thumbnail, and Details names the extension to install, with a button to the Formats pane. Once an extension is working, Tagivy reads those videos again and adds their thumbnails and media information.
- Details shows the camera a video was shot with, and where: a Location section with a map of the spot and its coordinates; click the map to open it in Maps. They appear for videos whose files record them, such as iPhone videos, and for Canon XF clips, whose camera is read from the clip's XML file. Tagivy reads them from the file when Details opens and doesn't store or change them. The map is loaded from Apple Maps.
- Tagivy is available in Japanese. It follows the language set for Tagivy, or for your Mac, in System Settings > General > Language & Region.
- Details sections can all be collapsed or expanded at once with the button next to the file name, or by Option-clicking a section's title. The copy button next to the file name shows a checkmark after copying.
- View > Aspect Ratio Grid (Option-Command-0), also a button in the toolbar next to the thumbnail size controls, shows each video whole in its thumbnail, as in Photos, so landscape and portrait videos keep their shape. Each row is as tall as its tallest video, so rows of landscape videos fit without empty space above and below each picture; a row with a portrait video stays square. Choose it again to go back to square thumbnails. Tagivy remembers the choice.
- Filters and smart filters can match videos by orientation: landscape, portrait, or square. Orientation is how the video plays, so an iPhone video shot upright is portrait.
- Pinch on the trackpad to zoom the video grid in or out, a column at a time.
- View > Focus Next Pane (Control-Tab) and Focus Previous Pane (Control-Shift-Tab) move the keyboard focus between the sidebar, the video grid, and the Tags inspector's search field, even while you're typing in a text field. Hidden panes are skipped.
- Drag from empty space in the video grid to select the videos inside a rectangle. Videos show as selected while the rectangle passes over them. Hold Shift or Command to add to the selection.
- Skimming: move the pointer across a thumbnail in the video grid to see the video at that point, as in Final Cut Pro. A thin bar along the bottom of the thumbnail shows how far into the video you are, and moving away shows the thumbnail again. Skimming is silent and only reads the video. While a video's frames are still being made, such as for an MXF clip, it shows the nearest frame that's ready. The frames are made the first time you rest the pointer on a video and are kept in the thumbnail cache, so Settings > General counts them and Clear… removes them. Videos on a disconnected drive or still in iCloud show their thumbnail as before. Turn it off or on with View > Skimming; Tagivy remembers the choice, and you can give it a shortcut in Settings > Shortcuts.
- Filters and smart filters can match videos by codec and by frame rate. Codec offers the codecs of the videos in your library, such as HEVC / H.265 or Apple ProRes 422. Frame rate takes a minimum and a maximum, like duration, with stops at common rates from 24 to 240 fps; each rate also covers its NTSC counterpart, so 30 fps finds 29.97 fps videos and 24 fps finds 23.976 fps ones. Videos whose codec or frame rate isn't known, such as ones Tagivy can't read yet, don't match. Smart filters that use these conditions don't open in earlier versions of Tagivy.
- Videos can be grouped by orientation, codec, or frame rate. Orientation groups are always landscape, portrait, then square; codec groups are named as in Details and ordered A to Z or Z to A; frame rate groups fold NTSC rates into the rate they stand for, such as 29.97 fps into 30 fps, and put 120 fps and above together. Grouping by resolution uses the same tiers as the resolution filter: 720p or lower, 1080p, 1440p, 4K, and 8K. Videos whose value isn't known are grouped last. Each kind of grouping remembers its own order, as Finder does for each column: codecs start A to Z, the others newest or largest first.
- View > Expand All Groups and Collapse All Groups open or close every group in the grid, and so does Option-clicking a group's title; both commands are also in a group title's shortcut menu.
- In the video grid, Shift with Home or End selects every video from the selected one to the first or last video, and Shift with Page Up or Page Down extends the selection by a page, as in Finder's list view.
- The Tags inspector lists the tags you assigned most recently first, under Recently Used, while the search field is empty. Down Arrow moves from the search field into the tag list. Return adds the tag named exactly as you typed it, or, when no tag has that name, creates it and adds it, as the line under the search field says; to pick a tag that only partly matches, press Down Arrow first. With nothing typed, Return adds the first listed tag the selected videos don't all have yet.
- Tagivy imports AVCHD video (MTS and M2TS), including clips inside a camera card's AVCHD folder. Videos that macOS can't read are still added and can be tagged, with a placeholder thumbnail.
- Video > Copy Filename, also in the video grid's shortcut menu, copies the names of the selected videos, one per line. It has no shortcut at first; give it one in Settings > Shortcuts.

### Changed

- The Check for Updates item in the Tagivy menu and in Settings now says what the updater is doing: Checking for Updates…, Downloading Update…, Preparing Update…, then Relaunch to Install Update. An update downloading in the background also appears in the bottom-left corner of the sidebar with its progress, so a slow connection no longer looks like a stuck, dimmed menu item.
- In the confirmation for removing videos from the library, Return chooses Remove and Escape cancels, so it works from the keyboard. Remove is the default button because the original files stay on your Mac and Undo brings the videos back.
- Thumbnail zoom changes the grid one column at a time, as in Photos: the − and + buttons, the slider between them, and View > Zoom In (Command-+) and Zoom Out (Command-−) each add or remove a column, and the thumbnails always fill the row. Resizing the window keeps the number of columns and resizes the thumbnails, using fewer columns only when thumbnails would get too small. With few columns, large thumbnails are redrawn sharper from the video while they are shown; Tagivy keeps these in memory only, so the thumbnail cache on disk doesn't grow. Actual Size (Command-0) returns to as many columns as fit at the default size. The zoom you chose earlier becomes the matching number of columns.
- The ⌘1–⌘4 hints in the sidebar appear only while you hold Command by itself.
- When app lock is on, the lock screen works like the Passwords app: while Tagivy is in front, touch the sensor to unlock, with no dialog to click through first. Use Password… turns the screen into a field for your Mac login password, and Escape goes back to Touch ID. When Touch ID can't be used, such as with the lid closed, the password field appears right away.
- Thumbnails in the grid are square, as in Photos: each video fills its square, so rows of landscape and portrait videos line up.
- Zooming the thumbnails animates as in Photos: thumbnails grow or shrink in place, and the selected video, or the one nearest the middle, stays where it is on screen.
- Thumbnails sit directly on the window, as in Photos, without a gray card behind each one. A selected video has a ring in the accent color around its thumbnail and a highlighted name; the video under the pointer has a light gray ring. In Aspect Ratio Grid, each video is centered in its square and the ring follows its shape.
- Removed videos shrink away as soon as you confirm, and the videos around them close the gap. Removing videos and undoing a removal no longer take seconds in large libraries.
- View > Show File Names turns off the names under the thumbnails, leaving only the pictures so more rows fit. Turn it on again to show them. Tagivy remembers the choice.
- The duration shows in the bottom-right corner of each thumbnail, as in Photos, instead of a line under the name; a small mark next to it shows portrait videos in square thumbnails. While you skim, it shows the time of the frame you're looking at, and fades back so the frame stays clear.
- Pointing at a video in the grid no longer shows its name in a tooltip over the thumbnail, which covered the picture. A name that's cut short under its thumbnail shows in full when you point at the name.
- Results of a single action, such as removing videos or relinking a video, appear as a notice at the bottom of the window instead of a banner above the grid. After removing videos, the notice has an Undo button, and Edit > Undo still works after it closes. Notices slide up as they appear and down as they close.
- A finished or cancelled import shows its result as a notice at the bottom of the window instead of a banner you close by hand; View in the notice shows the imported videos. The banner above the grid appears only while an import is in progress or when it fails.
- The Tagivy window opens at the size and position you left it, instead of centered at a default size.
- Toolbar buttons show their keyboard shortcut in the tooltip, such as Aspect Ratio Grid (Option-Command-0), and follow shortcuts you change in Settings > Shortcuts. In a narrow window, the thumbnail size controls and the Aspect Ratio Grid button move into the toolbar's overflow menu first.
- In the Tags inspector's compact layout, Up and Down Arrow move to the tag on the line above or below; Left and Right Arrow still move to the previous or next tag.

### Fixed

- Dragging several selected videos onto a tag in the sidebar adds the tag to all of them again, not only to the video you dragged.
- Home, End, Page Up, and Page Down scroll the video grid.
- New Tag (Shift-Command-N) in the sidebar stays open, with what you've typed, while videos are being imported and Tagivy is still adding their thumbnails and media information.
- Naming a new tag or renaming a tag or smart collection in the sidebar no longer jumps back and selects what you've typed each time an imported video finishes processing.
- Collapsed groups in the grid sit directly one under another, without empty space between them.
- After View shows the videos you just imported, commands such as Remove from Library (Command-Delete) act on them right away.

## [1.0.18] - 2026-11-28

### Added

- Drag selected videos, a tag, or a smart filter from the library to Finder, video editors such as Premiere Pro, or other apps to copy or import the original files. A tag includes the videos of its subtags. Unavailable and offline videos are left out, and dragging into Finder copies the files instead of moving them. Videos that are still in iCloud are included, and the app that receives them downloads them. While a drag is outside Tagivy, the dragged image shows how many videos it exports and, if any, how many it leaves out.
- Export a tag, a smart filter, or selected videos to Premiere Pro, DaVinci Resolve, Final Cut Pro, or JianYing (剪映) with Export to Editing App in their shortcut menus. Premiere Pro and DaVinci Resolve share one XML item, and import the saved file as a bin named after the exported tag or the saved file, with subtags as bins inside it and videos without tags in their own bin (in DaVinci Resolve, use Import > Media from File); Final Cut Pro imports the FCPXML file as an event with keywords and keyword collections. A subtag keeps the tags above it: its bin, or its keyword collection in Final Cut Pro, sits inside folders named after its parent tags, and the export is named after the tag path, such as 旅行_海边. JianYing imports a timeline with the videos placed one after another. Each clip's tags also appear in its Log Note or notes, and the original videos are not changed. Videos still in iCloud are included; unavailable and offline videos, and videos whose length isn't known yet, are left out.
- Select one or more tags, or a smart filter, in the sidebar and press Delete or Command-Delete to delete them. Tags are deleted right away, and the notice that follows has an Undo button; deleting several tags at once is a single undo step. A smart filter still asks first. Only tags can be selected together; with several selected, the sidebar's shortcut menu acts on all of them: Delete N Tags, Color, and Merge Into, each a single undo step. Right-clicking a tag outside the selection acts on that tag only.
- Notices that need no answer, such as a finished export, appear at the bottom of the window and show how long until they close. Pointing at a notice keeps it open.
- Tagivy checks for updates at launch and every hour. By default it downloads a new version in the background, then shows Relaunch to Install in the bottom-left corner of the window, and Check for Updates… in the Tagivy menu becomes Relaunch to Install Update; point at the button to see which version it installs. If you don't relaunch, the update installs when you quit. Check for Updates shows its progress in the same place. In Settings > Updates you can turn off automatic checks or background downloads, or choose to receive beta versions. Checking for updates is the only network access, and it goes through the updater rather than the app itself.
- If you run a beta, Settings > Updates and the About window show its beta number, such as 1.0.18 Beta 6 (Build 24), and Receive beta versions is turned on for you; it stays on after an update to a release until you turn it off.
- Keyboard shortcuts for common commands, each listed in the menu bar. A new Video menu acts on the selected videos: Open (Command-O, or Command-Down Arrow in the grid), Quick Look (Command-Y), Show in Finder (Shift-Command-R), Copy Pathname (Option-Command-C, one path per line for several videos), Add Tags (Command-K, which opens the Inspector and puts the cursor in its tag field), Export to Editing App, and Remove from Library (Command-Delete). In the View menu, Command-3 and Command-4 show Untagged and Unavailable Videos; Zoom In (Command-+), Zoom Out (Command-−), and Actual Size (Command-0) change the thumbnail size; Control-Command-S and Option-Command-I show or hide the sidebar and Inspector; and the menu has Hide Toolbar and Enter Full Screen. In the File menu, Scan for New Videos is Command-R and Save as Smart Collection… is Command-S. The Window menu adds Zoom and Bring All to Front. Press Return on a selected tag or smart filter in the sidebar to rename it.

### Changed

- Tag changes in the Inspector take effect right away, without an Apply step.
- Inspector tags appear as capsules, in a List or Compact layout you can switch beside the search field.
- Switching videos no longer reloads the Inspector's tag list; the selection's tags slide to the top.
- Tag counts in the sidebar update right away and roll to their new value.
- Thumbnails that load later fade in instead of appearing abruptly.
- When resizing thumbnails changes how many fit in a row, they glide to their new positions instead of jumping.
- When you change filters or search, thumbnails that still match glide to their new positions, ones that no longer match fade out, and new matches fade in. Large changes switch at once, and with Reduce Motion on the grid crossfades instead.
- Changes in a filter's editor apply as you make them, so the editor no longer has Cancel, Done, or Remove buttons; press Return or Escape, or click outside it, to close it, and use the × on a filter to remove it. Untagged applies as soon as you choose it, without opening an editor.
- Date, duration, file size, and resolution filters use a slider that clicks into common values and otherwise slides freely, with a field beside it where you can type an exact value such as 90 s or 1.5 GB. Hold Option while dragging to slide past the common values.
- Duration, file size, and resolution filters take a minimum and a maximum, such as Duration 1–5 min or Resolution 1080p–4K. Drag either knob to the end of the slider, clear its field, type 0, or click the × beside it to leave that end open; if both ends are left open, the filter is removed when its editor closes. The file size slider starts at 1 MB. Filters saved earlier keep their minimum with no maximum. Resolution filters, grouping, and sorting treat portrait and widescreen videos like standard 16:9 ones: a portrait 1080 × 1920 video counts as 1080p, and a widescreen 3840 × 1608 video as 4K. Date filters keep a single value, labeled Within last.
- Settings uses the standard Mac layout: a toolbar with Import, Privacy, and Updates panes, a window that fits each pane, and help text under each option. Settings reopens on the pane you viewed last, and About Tagivy opens the standard About window.
- The View menu no longer shows Show Tab Bar, since Tagivy windows don't use tabs.
- In the grid's shortcut menu, Open, Show in Finder, and Copy Pathname (formerly Copy Full Path) act on all selected videos, the same as in the Video menu.

### Fixed

- Thumbnails that were already on screen no longer flash blank when a filter change reloads the grid.
- Libraries carried over from earlier versions no longer keep folders that can never be opened again. When every video in such a folder is also found through another folder, or the folder has no videos, Tagivy removes the folder at launch, so scanning no longer counts it as a folder it could not scan; the videos and their tags stay. To scan a removed folder again, add it again. Videos found only through such a folder stay listed as needing access, and are not retried in the background.
- When a different file replaces a video at the same location, the earlier video and its tags move to Unavailable instead of appearing available without a file.
- When the library cannot be loaded, the system log records only the error type and code, without file paths.
- Save in the search bar is now disabled until you add a search, filter, or sort beyond the current tag or view, matching Clear.
- Command-A selects all videos in the grid, also while the sidebar has focus, as in Finder and Photos, and Cut, Copy, Paste, and Select All work in text fields.
- Undo after creating, renaming, updating, or deleting a smart filter reverts that change, instead of an earlier, unrelated change such as an import.
- Changing a tag's color, renaming, creating, or deleting a tag no longer opens every collapsed tag in the sidebar. Tags you collapse stay collapsed after relaunching, and a new or moved tag opens its parent so you can see it.
- In a tag's shortcut menu, Color checks the current color, and Merge Into no longer lists the tag's own subtags.
- The Window menu item that brings back the library window is now named Show Main Window instead of Show Library.
- The Tagivy menu has the standard Services, Hide Tagivy (Command-H), Hide Others (Option-Command-H), and Show All items.

## [1.0.17] - 2026-11-23

### Fixed

- Libraries that contain folders whose access record was never saved load again at startup instead of failing as a whole.
- Search, thumbnail size, and scan in the toolbar stay usable when the library cannot be loaded, and the library recovers from the error once it loads.

## [1.0.16] - 2026-11-23

### Fixed

- The Inspector keeps both tabs aligned with their header, and scrolling leaves room around the first and last rows.
- The library toolbar stays usable when optional library information cannot be loaded.
- Import and operation messages occupy space only while visible. Returning from Recently Added to All Videos no longer leaves a blur over the first thumbnails.

## [1.0.15] - 2026-11-23

### Changed

- Settings opens in a separate window and keeps its sidebar visible. Use Command-W to close the active window.
- The View menu includes controls for the library sidebar, Inspector, and thumbnail size.

### Fixed

- Undo while typing stays in the text field instead of undoing changes to the library.
- Empty search and filter results no longer suggest importing videos.
- Inspector help wraps in narrow panes, the library title aligns with the grid, and sidebar selection has more room around its icon.

## [1.0.14] - 2026-11-21

### Fixed

- Restoring access to a video at its original path no longer reads the video contents. Originals that only exist in iCloud can be associated without downloading them.
- Restore access from an enclosing folder and continue checking other records when a file location does not respond.

## [1.0.13] - 2026-11-21

### Changed

- The macOS app is now called Tagivy.
- Tagivy uses a new macOS app identity and starts with a separate local library. Existing FileFacet tags, preferences, thumbnails, and folder permissions are not imported automatically. Keep FileFacet if you still need your previous library.

## [1.0.12] - 2026-11-21

### Fixed

- Retried verification of protected videos after FileFacet regained authorized access, while preserving file identity checks.
- Kept the thumbnail badge and Inspector in sync when original files are unavailable, awaiting access verification, or not downloaded.
- Skipped known cloud placeholders during source recovery without requesting downloads.

## [1.0.11] - 2026-11-20

### Changed

- Replaced thumbnail status text badges with compact system icons, distinguishing iCloud originals that are not downloaded from unavailable videos and offline drives.
- Kept existing covers visible for iCloud placeholders and skipped those files during thumbnail generation without requesting downloads.

## [1.0.10] - 2026-11-20

### Fixed

- Kept background thumbnail work from being discarded by scans when the video and its source have not changed.
- Resumed thumbnail generation automatically when a temporarily unavailable video location becomes accessible again.

## [1.0.9] - 2026-09-21

### Added

- Added Restore Access to reconnect unavailable videos after confirming their original folders, with content verification, progress, and cancellation.

### Changed

- Kept All Videos and Recently Added first with Command-1 and Command-2. Untagged and Unavailable Videos appear only when nonempty and have no numeric shortcuts.
- Kept folders authorized for recovery separate from new-video scan scope.

### Fixed

- Verified original content before automatically reconnecting lost file associations through existing folder access.
- Prevented outdated background media results from replacing newer metadata or thumbnails.
- Prioritized visible videos when rebuilding missing thumbnails, reused existing media information, and reduced repeated cache scans.
- Loaded thumbnails in the background and updated individual cards to improve responsiveness and clear hover highlights promptly.
- Fixed relinking readable original videos rejected by AVFoundation's playability flag while retaining content and media checks.

## [1.0.8] - 2026-08-30

### Added

- Added on-demand scans for new videos in previously selected folders, with temporary Quick Look previews, selectable results, and optional folder access recovery for individually imported videos.

### Changed

- Completed scan sessions now close their temporary sidebar category and reveal every video added during the session in Recently Added; sessions containing an existing record reveal the handled videos in All Videos.
- Aligned tag-draft metadata, filter fields, and related action buttons with the native macOS text hierarchy.

### Fixed

- Fixed the Quick Look panel remaining visible with an empty selection after video playback ended and the user pressed Escape.
- Fixed scan results remaining onscreen when the user selected the already-active library category, compressed folder-import choices, and inconsistent singular scan feedback.
- Fixed long Inspector tag lists briefly compressing their row spacing while calculating the scrollable content size.

## [1.0.7] - 2026-08-07

### Added

- Added video-grid grouping by added, created, or modified date, duration, file size, and resolution, with independent group ordering, counts, collapsible sticky headers, and a direct clear control.
- Recently Added now temporarily groups videos by newest added date and restores the previous grouping preference when leaving the category.

### Fixed

- Sidebar names now use the available space up to their right-aligned counts, while counts remain fully visible in both selected and unselected rows.

## [1.0.6] - 2026-08-07

### Added

- Added a unified Unavailable Videos category for temporarily offline and inaccessible videos, with `Command-1` through `Command-4` shortcuts for the four preset library categories.
- Inaccessible videos can now be relinked to an original file or removed from FileFacet while retaining their tags, cached thumbnail, and media information until the user decides.

### Changed

- Completed imports now select and reveal every video handled by the batch: new-only batches open Recently Added, while batches containing existing records open All Videos.
- Recently Added now uses a fixed newest-first system ordering without changing user sorting in other categories; manually changing categories also starts at the top with no video selected.
- Finished notifications now include a close control, and removal undo expires when the browsing context changes, a new import begins, or the notification is dismissed.
- Videos confirmed outside their known location or moved to the Trash now leave active library results and remain available for recovery; relinking only proceeds automatically when the complete content fingerprint matches.

## [1.0.5] - 2026-07-31

### Added

- Added a visible rule bar for combining filename, tag, untagged, date, duration, file-size, and resolution filters with “match all” or “match any” relationships.
- Added sorting by filename, added, created, or modified date, duration, file size, and resolution.
- Added saved Smart Collections with live result counts, rule preview, revert, update, save-as, inline rename, and deletion.
- Added `Command-F` for filename search and `Shift-Command-F` for adding a filter condition.
- The Inspector now groups container, video-codec, audio-codec, profile, rate, depth, color, and rotation source information while keeping cached details available for offline videos.

### Changed

- Search, filters, and sorting now remain within the selected system category or tag scope, and filter editors apply their draft once after confirmation.
- Thumbnail generation now falls back to Quick Look when AVFoundation cannot extract a frame; files unsupported by both macOS media paths continue to use the generic video icon.

### Fixed

- Pressing Escape now cancels inline renaming for tags and Smart Collections, while Return or focus loss saves a valid name consistently.

## [1.0.4] - 2026-07-31

### Added

- Folder imports can now create hierarchical FileFacet tags from the directory structure, with an optional root tag for each selected folder.
- Added a shared folder-import preference for the File menu, `Shift-Command-I`, and Finder drops, including “Ask Every Time” and an option to remember the chosen method.
- Videos on disconnected external drives now remain visible, searchable, and taggable with their cached thumbnails and metadata. FileFacet marks them as offline, provides a dedicated Offline collection, and restores file access automatically when an authorized drive reconnects.

### Changed

- Finder aliases, symbolic links, and macOS packages are skipped consistently when importing folders.

## [1.0.3] - 2026-07-30

### Added

- Added complete English and Simplified Chinese localization across menus, the library, import flows, tag management, settings, App Lock, errors, tooltips, and accessibility labels.
- FileFacet now follows the language configured in macOS, including the per-app language setting, and falls back to English for unsupported languages.

### Fixed

- Corrected library video-count subtitles and English singular/plural feedback for overlapping imports, removing videos, and restoring videos.

## [1.0.2] - 2026-07-18

### Changed

- “Import Videos and Folders…” accepts multiple videos, multiple folders, or a mixture in one selection, using the same import scope and processing rules as drag and drop.
- Sidebar tags can be sorted manually, by name, or by unique video count in descending order. Parent counts include all descendants, tag hierarchy remains editable while automatic sorting is active, and switching back to manual sorting restores the saved order.

## [1.0.1] - 2026-07-17

### Changed

- Published the source under the MIT License and added public build instructions, privacy boundaries, and a security-reporting entry point.
- Added GitHub Actions build checks and the GitHub Release publishing workflow.

### Fixed

- Fixed the sidebar tag group failing to collapse and expand again.

## [1.0.0] - 2026-07-16

### Initial Release

- Import videos from multiple folders, or drag multiple videos, multiple folders, or a mixture into the content area. The unified library recognizes files that were already imported.
- Import Finder tags once when a video first enters the library, then manage top-level and hierarchical tags independently in FileFacet.
- Create, rename, move, merge, and batch-select tags, assign them by dragging, apply edits later, and undo the last change.
- Browse a native three-column layout with a video grid, search, built-in categories, tag filters, details, and a remembered thumbnail size.
- Preview with Quick Look, open videos in the default player, reveal them in Finder, and copy file paths or names.
- Remove one or more videos from the library with the context menu or `Command-Delete`, keep the original files, and undo the removal.
- Keep removal undo available across imports. If the same original video was reimported, undo merges the records and restores its tags. Expired undo cleanup removes unreferenced thumbnails and file authorizations, while failed removals preserve pending tag edits.
- Protect the library with an optional authentication setting, privacy cover, idle locking, and macOS system authentication.
- Open Settings with the app menu or `Command-,` in a dedicated main-window workspace. The app-menu About command opens the About section and shows the current version and build.
- Maintain imported video locations and deletion state silently; newly discovered videos always require manual import.

### Fixed

- Fixed the inline field disappearing immediately after creating a tag from the sidebar.
- Fixed dragging multiple selected tags moving only one tag.
- Fixed an old search query remaining active after import and hiding videos after selecting another tag.
- Unified import progress, cancellation, and results below the content title so completed results no longer occupy the window title.
- Added stage and batch progress for multi-file drops, while continuing with remaining files after one file fails.
- Used the system copy or prohibited cursor while videos are dragged over the content area, keeping the grid fully visible.
- Fixed temporary sandbox URLs from Finder drops being mistaken for failures to establish persistent access.
- Merged overlapping parent folders, child folders, and contained files, with separate feedback for empty folders, processing failures, and unreadable items.
