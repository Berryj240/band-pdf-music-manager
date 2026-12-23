# Kobo setup pages (/kobo-setup and the public /koreader-setup)

Code: `bmm/setup.py` (what the website hands the page) and `templates/kobo_setup.html` (the page,
which does the installing in the browser).

| Piece | Comes from | To change it |
|---|---|---|
| KOReader | GitHub release named in `kobo_setup.json` (`koreader`) | try a new release on a Kobo, change the line |
| Menu (NickelMenu) | GitHub, `latest` or a tag such as `v0.6.0` (`nickelmenu`) | nothing to do |
| KOReader "book" (KFMon) | the zip in this folder (`kfmon_zip`) | replace the zip, update the line |
| Plugins | `../kobo-plugins/` | change the plugin there and bump its version |
| KOReader settings | `koreader/`, laid out like KOReader's folder | edit the files |
| Settings for playing music | `band_settings.json` (touch settings, the simple settings such as landscape, sleep and power off, the status bar) | edit the file: Set up a device and Band Updater's **Restore band taps, gestures, sleep and view settings…** (`GET /api/kobo/band-settings`) both read it |

After a new KOReader version is pushed, the first setup fetches it from GitHub and keeps a copy in the admin's
Dropbox (`Apps/<app name>/Site data/KOReader/`). Every setup after that downloads it straight from there, and the
older version is deleted. Delete those files to make the website fetch the version again.

`public_daily_installs` (default 20) limits KOReader downloads from the public page each day.

Settings files are copied only to a device that hasn't got them. On a device that has its own:
- gestures (a short list, see `koreader/settings/gestures.lua`): **Replace** is offered (unticked); the old file is backed up;
- `settings.reader.lua`: only the two touch settings (`default_highlight_action = "nothing"`,
  `disable_double_tap = true`) are set, ticked on the band page and unticked on the public page.

The band page also signs the Kobo in for Band Sync Tool (`settings/bandsync.lua`: `site`, `key`,
`kobo_id`, `band_name`, `names`, optional `player` and `local_root`) through
`POST /api/kobo-setup/kobo-key`, so nobody types the band password on the Kobo.
