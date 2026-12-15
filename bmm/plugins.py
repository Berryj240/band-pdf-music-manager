"""The KOReader plugins in this repo, for the Kobo setup page (and later Band Updater).

Two folders, one folder per plugin inside each (e.g. kobo-plugins/bandrawmerger.koplugin/):
- kobo-plugins/        released versions
- kobo-plugins-beta/   test versions (and plugins not released yet)

Releasing = copying the tested plugin folder into kobo-plugins/. The manifest is built from
what's there: each plugin's version (from its _meta.lua) and every file's size and SHA-1.
The beta manifest has, for each plugin, whichever is newer: the beta or the release.

Fields read from _meta.lua:
    fullname, description          shown to people
    band_hidden = true             not offered to devices that don't have it
    band_essential = true          always installed (e.g. Band Sync Tool)
    band_public = true             also offered on the public setup page (no login)
    band_beta_only = true          only for Kobos with Beta test versions on, until it's released
                                   (otherwise a plugin only in kobo-plugins-beta/ reaches every Kobo)
    band_requires = "bandsync 0.2.0, bandannotator 0.1.0"
                                   plugins (and minimum versions) it needs
    band_kind = "game"             what sort of plugin it is; "game" = a game for Band Chat & Games
                                   (Band Updater's games-only list); no line = an ordinary plugin

kobo-plugins/remove.txt (optional) lists plugin folders devices should remove, one per
line; # starts a note. Settings files are never served.
"""

import hashlib
import os
import re

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLUGINS_DIR = os.path.join(HERE, 'kobo-plugins')
BETA_DIR = os.path.join(HERE, 'kobo-plugins-beta')
CHANNEL_DIRS = {'stable': PLUGINS_DIR, 'beta': BETA_DIR}

# Never served, whatever is in the folder.
NEVER_SERVE = {'desktop.ini', 'thumbs.db', '.ds_store'}
VERSION_LINE = re.compile(r'version\s*=\s*["\']([^"\']+)["\']')
FULLNAME_LINE = re.compile(r'fullname\s*=\s*_?\(?\s*["\']([^"\']+)["\']')
DESCRIPTION = re.compile(r'description\s*=\s*_?\(?\s*(?:\[\[(.*?)\]\]|"([^"]*)"|\'([^\']*)\')', re.S)
HIDDEN_LINE = re.compile(r'band_hidden\s*=\s*true\b')
ESSENTIAL_LINE = re.compile(r'band_essential\s*=\s*true\b')
PUBLIC_LINE = re.compile(r'band_public\s*=\s*true\b')
BETA_ONLY_LINE = re.compile(r'band_beta_only\s*=\s*true\b')
KIND_LINE = re.compile(r'band_kind\s*=\s*["\']([a-z_]+)["\']')
REQUIRES_LINE = re.compile(r'band_requires\s*=\s*["\']([^"\']*)["\']')
FOLDER_NAME = re.compile(r'^[A-Za-z0-9_\-]+\.koplugin$')
VERSION_OK = re.compile(r'^\d+[.\d]*$')

_cache = {}   # channel -> (signature, manifest)


def channel_name(channel):
    """'beta' or 'stable' (anything else counts as stable)."""
    return 'beta' if channel == 'beta' else 'stable'


def version_key(v):
    """'1.10.2' -> (1, 10, 2); unreadable versions sort as oldest."""
    if not isinstance(v, str) or not VERSION_OK.match(v):
        return (-1,)
    return tuple(int(n) for n in re.findall(r'\d+', v))


def _served(name):
    low = name.lower()
    return not (low.startswith('.') or low in NEVER_SERVE or low.endswith('.pyc'))


def _plugin_files(folder_path):
    """[(relative path with /, full path)] of the files a plugin folder ships, sorted."""
    out = []
    for root, dirs, files in os.walk(folder_path):
        dirs[:] = sorted(d for d in dirs if _served(d))
        for name in sorted(files):
            if _served(name):
                full = os.path.join(root, name)
                rel = os.path.relpath(full, folder_path).replace(os.sep, '/')
                out.append((rel, full))
    return out


def _signature():
    sig = []
    for base in (PLUGINS_DIR, BETA_DIR):
        if not os.path.isdir(base):
            continue
        for root, dirs, files in os.walk(base):
            dirs.sort()
            for name in sorted(files):
                p = os.path.join(root, name)
                try:
                    st = os.stat(p)
                except OSError:
                    continue
                sig.append((p, st.st_size, st.st_mtime_ns))
    return tuple(sig)


def _read_remove_list(base_dir):
    path = os.path.join(base_dir, 'remove.txt')
    out = []
    try:
        with open(path, encoding='utf-8') as f:
            for line in f:
                line = line.split('#', 1)[0].strip()
                if line and FOLDER_NAME.match(line) and line not in out:
                    out.append(line)
    except OSError:
        pass
    return out


def _parse_requires(text):
    """'jbcloudstorage 1.4.0, jbpdfeditor >= 0.7.0' -> [{folder, version}] (bad parts dropped)."""
    out = []
    for part in (text or '').split(','):
        m = re.match(r'^\s*([A-Za-z0-9_\-]+?)(?:\.koplugin)?\s*(?:>=)?\s*(\d+[.\d]*)?\s*$', part)
        if not m or not m.group(1):
            continue
        out.append({'folder': m.group(1) + '.koplugin', 'version': m.group(2) or '0'})
    return out


def _read_meta(text):
    """The catalogue fields from a _meta.lua's text (it is never run)."""
    info = {}
    m = VERSION_LINE.search(text)
    info['version'] = m.group(1) if m else None
    m = FULLNAME_LINE.search(text)
    if m:
        info['fullname'] = m.group(1).strip()
    m = DESCRIPTION.search(text)
    if m:
        desc = next(g for g in m.groups() if g is not None)
        desc = ' '.join(desc.split())
        if desc:
            info['description'] = desc[:500]
    info['hidden'] = bool(HIDDEN_LINE.search(text))
    info['essential'] = bool(ESSENTIAL_LINE.search(text))
    info['public'] = bool(PUBLIC_LINE.search(text))
    info['beta_only'] = bool(BETA_ONLY_LINE.search(text))
    m = KIND_LINE.search(text)
    info['kind'] = m.group(1) if m else ''
    m = REQUIRES_LINE.search(text)
    info['requires'] = _parse_requires(m.group(1)) if m else []
    return info


def _build_folder(base_dir, channel):
    """({folder: plugin entry}, [skipped]) for one of the two folders."""
    plugins, skipped = {}, []
    if not os.path.isdir(base_dir):
        return plugins, skipped
    for folder in sorted(os.listdir(base_dir)):
        folder_path = os.path.join(base_dir, folder)
        if not (os.path.isdir(folder_path) and FOLDER_NAME.match(folder)):
            continue
        files, problem, meta = [], None, {}
        for rel, full in _plugin_files(folder_path):
            with open(full, 'rb') as f:
                data = f.read()
            files.append({'path': rel, 'size': len(data), 'sha1': hashlib.sha1(data).hexdigest()})
        if not problem:
            try:
                with open(os.path.join(folder_path, '_meta.lua'), encoding='utf-8') as f:
                    meta = _read_meta(f.read())
            except OSError:
                pass
            if not meta.get('version'):
                problem = "no version in _meta.lua"
            elif not any(x['path'] == 'main.lua' for x in files):
                problem = "no main.lua"
        if problem:
            print(f"--- kobo-plugins ({channel}): leaving out {folder}: {problem} ---")
            skipped.append({'folder': folder, 'channel': channel, 'reason': problem})
            continue
        entry = {'folder': folder, 'name': folder[:-len('.koplugin')], 'version': meta['version'],
                 'channel': channel, 'hidden': meta['hidden'], 'essential': meta['essential'],
                 'public': meta.get('public', False), 'beta_only': meta.get('beta_only', False),
                 'requires': meta['requires'], 'kind': meta.get('kind', ''), 'files': files}
        for k in ('fullname', 'description'):
            if meta.get(k):
                entry[k] = meta[k]
        plugins[folder] = entry
    return plugins, skipped


def build_manifest(channel='stable'):
    """{format, channel, plugins:[{folder,name,version,channel,fullname,description,hidden,
    essential,requires,files:[{path,size,sha1}]}], remove, skipped}."""
    channel = channel_name(channel)
    stable, skipped = _build_folder(PLUGINS_DIR, 'stable')
    remove = _read_remove_list(PLUGINS_DIR)
    chosen = dict(stable)
    if channel == 'beta':
        beta, beta_skipped = _build_folder(BETA_DIR, 'beta')
        skipped += beta_skipped
        for folder, entry in beta.items():
            have = chosen.get(folder)
            if have is None or version_key(entry['version']) > version_key(have['version']):
                chosen[folder] = entry
        for folder in _read_remove_list(BETA_DIR):
            if folder not in remove:
                remove.append(folder)
    plugins = [chosen[f] for f in sorted(chosen)]
    return {'format': 1, 'channel': channel, 'plugins': plugins, 'remove': remove, 'skipped': skipped}


def manifest(channel='stable'):
    """The manifest for a channel, rebuilt only when something in either folder changed."""
    channel = channel_name(channel)
    sig = _signature()
    cached = _cache.get(channel)
    if cached is None or cached[0] != sig:
        cached = (sig, build_manifest(channel))
        _cache[channel] = cached
    return cached[1]


def file_path(folder, rel, channel='stable'):
    """Full path of a file listed in that channel's manifest, or None (anything else is refused)."""
    for p in manifest(channel)['plugins']:
        if p['folder'] == folder:
            for f in p['files']:
                if f['path'] == rel:
                    return os.path.join(CHANNEL_DIRS[p['channel']], folder, *rel.split('/'))
    return None


def betas_on():
    """(12 Dec) Test versions are only for John's own band, whose site runs `main`. A site running
    the `stable` branch (other bands) offers released plugins only: no beta channel, nothing that's
    only in kobo-plugins-beta/. BETA_PLUGINS=on/off overrides the branch rule."""
    forced = os.environ.get("BETA_PLUGINS", "").strip().lower()
    if forced in ("on", "off"):
        return forced == "on"
    # (15 Dec) Not on Render (a test or a computer): on. On Render: only a site running `main` (John's band);
    # a branch Render doesn't say counts as `stable` (selfupdate.branch), so other bands are never given betas.
    from .selfupdate import branch, on_render
    if not on_render():
        return True
    return branch() == "main"


def kobo_manifest(channel="stable"):
    """What Band Updater gets. beta: whichever is newer of each plugin's beta and release.
    stable: the releases, plus any plugin only in kobo-plugins-beta/ so far (not released yet;
    the setup page installs those too), so every Kobo keeps them up to date, except those marked
    band_beta_only (13 Nov: Band Kingdoms), which only Kobos with Beta test versions on get.
    Where betas_on() is false, every Kobo gets the releases only."""
    if not betas_on():
        return manifest("stable")
    channel = channel_name(channel)
    beta = manifest("beta")
    if channel == "beta":
        return beta
    stable = manifest("stable")
    have = {p["folder"] for p in stable["plugins"]}
    plugins = stable["plugins"] + [p for p in beta["plugins"]
                                   if p["folder"] not in have and not p.get("beta_only")]
    plugins.sort(key=lambda p: p["folder"])
    return dict(stable, plugins=plugins)


def kobo_file_path(folder, rel, channel="stable"):
    """Full path of a file listed in that channel's Kobo manifest, or None."""
    for p in kobo_manifest(channel)["plugins"]:
        if p["folder"] == folder:
            for f in p["files"]:
                if f["path"] == rel:
                    return os.path.join(CHANNEL_DIRS[p["channel"]], folder, *rel.split("/"))
    return None
