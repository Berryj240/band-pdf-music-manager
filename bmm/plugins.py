"""The KOReader plugins in this repo, for the Kobo setup page and Band Updater.

One folder, kobo-plugins/, one folder per plugin inside it (e.g. kobo-plugins/bandrawmerger.koplugin/).
There are no separate test versions (17 Dec, John): a site's devices get the plugins on the branch the
site runs, so John's band (`main`) tries each new version first and other bands (`stable`) get it once
it's been merged there. The manifest is built from what's in the folder: each plugin's version (from
its _meta.lua) and every file's size and SHA-1.

Fields read from _meta.lua:
    fullname, description          shown to people
    band_hidden = true             not offered to devices that don't have it
    band_essential = true          always installed (e.g. Band Sync Tool)
    band_public = true             also offered on the public setup page (no login)
    band_requires = "bandsync 0.2.0, bandannotator 0.1.0"
                                   plugins (and minimum versions) it needs
    band_kind = "game"             what sort of plugin it is; "game" = a tool or game for Band Tools & Games
                                   (Band Updater's games-only list); no line = an ordinary plugin

kobo-plugins/remove.txt (optional) lists plugin folders devices should remove, one per
line; # starts a note. Settings files are never served.

Older Band Updaters may still ask for the "beta" channel; they get the same as everyone else, and every
entry says channel "stable" so they don't call anything a test version.
"""

import hashlib
import os
import re

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLUGINS_DIR = os.path.join(HERE, 'kobo-plugins')

# Never served, whatever is in the folder.
NEVER_SERVE = {'desktop.ini', 'thumbs.db', '.ds_store'}
VERSION_LINE = re.compile(r'version\s*=\s*["\']([^"\']+)["\']')
FULLNAME_LINE = re.compile(r'fullname\s*=\s*_?\(?\s*["\']([^"\']+)["\']')
DESCRIPTION = re.compile(r'description\s*=\s*_?\(?\s*(?:\[\[(.*?)\]\]|"([^"]*)"|\'([^\']*)\')', re.S)
HIDDEN_LINE = re.compile(r'band_hidden\s*=\s*true\b')
ESSENTIAL_LINE = re.compile(r'band_essential\s*=\s*true\b')
PUBLIC_LINE = re.compile(r'band_public\s*=\s*true\b')
KIND_LINE = re.compile(r'band_kind\s*=\s*["\']([a-z_]+)["\']')
REQUIRES_LINE = re.compile(r'band_requires\s*=\s*["\']([^"\']*)["\']')
FOLDER_NAME = re.compile(r'^[A-Za-z0-9_\-]+\.koplugin$')
VERSION_OK = re.compile(r'^\d+[.\d]*$')

_cache = {}   # "manifest" -> (signature, manifest)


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
    for base in (PLUGINS_DIR,):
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
    m = KIND_LINE.search(text)
    info['kind'] = m.group(1) if m else ''
    m = REQUIRES_LINE.search(text)
    info['requires'] = _parse_requires(m.group(1)) if m else []
    return info


def _build_folder(base_dir, channel="stable"):
    """({folder: plugin entry}, [skipped]) for the plugins folder."""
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
                 'public': meta.get('public', False),
                 'requires': meta['requires'], 'kind': meta.get('kind', ''), 'files': files}
        for k in ('fullname', 'description'):
            if meta.get(k):
                entry[k] = meta[k]
        plugins[folder] = entry
    return plugins, skipped


def build_manifest(channel=None):
    """{format, channel, plugins:[{folder,name,version,channel,fullname,description,hidden,
    essential,requires,files:[{path,size,sha1}]}], remove, skipped}. `channel` is ignored (older
    Band Updaters send it)."""
    plugins, skipped = _build_folder(PLUGINS_DIR)
    return {'format': 1, 'channel': 'stable', 'plugins': [plugins[f] for f in sorted(plugins)],
            'remove': _read_remove_list(PLUGINS_DIR), 'skipped': skipped}


def manifest(channel=None):
    """The manifest, rebuilt only when something in the folder changed. `channel` is ignored."""
    sig = _signature()
    cached = _cache.get("manifest")
    if cached is None or cached[0] != sig:
        cached = (sig, build_manifest())
        _cache["manifest"] = cached
    return cached[1]


def file_path(folder, rel, channel=None):
    """Full path of a file listed in the manifest, or None (anything else is refused)."""
    for p in manifest()['plugins']:
        if p['folder'] == folder:
            for f in p['files']:
                if f['path'] == rel:
                    return os.path.join(PLUGINS_DIR, folder, *rel.split('/'))
    return None


def kobo_manifest(channel=None):
    """What Band Updater gets: every plugin in the folder (the band's choices are applied by
    bandplugins.apply_to_manifest). `channel` is ignored."""
    return manifest()


def kobo_file_path(folder, rel, channel=None):
    """Full path of a file listed in the Kobo manifest, or None."""
    return file_path(folder, rel)
