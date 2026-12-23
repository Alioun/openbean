"""发布目标和 Sparkle 订阅源 appcast.xml 的小工具（bin/release、bin/publish 调用）。

发布目标只有一个：下面的 REPO 和 BRANCH。下载地址、Release 页、订阅源地址都从它们算出来，脚本里不再各写一份。

发布目标（bin/release、bin/publish）：
  python3 -I Scripts/appcast.py --target                  # 打印：仓库<TAB>分支<TAB>订阅源地址
  python3 -I Scripts/appcast.py --download-url <版本号>     # 打印 DMG 的下载地址
  git remote get-url origin | python3 -I Scripts/appcast.py --check-remote

发布前检查（bin/release）：
  python3 -I Scripts/appcast.py --preflight <appcast.xml> <App/project.yml>
  python3 -I Scripts/appcast.py --config <App/project.yml>   # 只查项目配置（bin/publish 用，版本已在 appcast 里）

  查 App/project.yml：SUFeedURL 是发布目标的订阅源；SUPublicEDKey 有、是 32 字节的 Ed25519 公钥、不是上游的；
  版本号不是上游发过的，构建号比上游发过的都大。--preflight 还查 appcast.xml：条目都指向发布目标，
  构建号比已有的都大，版本号没发过。都通过就打印：版本号<TAB>构建号<TAB>公钥；不通过把每一条写到 stderr，退出 1。

加一个版本（bin/release）：
  python3 -I Scripts/appcast.py <现有 appcast.xml> <输出路径> --version 0.6.0 --build 7 \\
      --length <字节数> --signature <sign_update 给的 edSignature> \\
      [--notes en=<英文说明.md>] [--notes zh-Hans=<中文说明.md>]

  下载地址由版本号算出，不能另给。现有文件不存在就新建；新条目插在最前面，其余内容原样保留。
  写完重新解析一遍，确认是合法 XML。
  --notes 把 Markdown 发布说明内嵌进 <description sparkle:format="markdown" xml:lang="…">（Sparkle 2.9+，
  macOS 12+），更新窗口里显示。Sparkle 按用户的语言偏好在同名节点里挑（NSBundle.preferredLocalizations），
  挑不到就用第一个，所以英文排第一当默认。只给中文不给英文会被拒绝（别的语言的用户会看到中文）。

读出某个版本的下载信息（bin/publish）：
  python3 -I Scripts/appcast.py --enclosure <appcast.xml> <版本号>   # 打印：地址<TAB>字节数<TAB>签名

查订阅源（bin/publish）：
  python3 -I Scripts/appcast.py --check-feed <appcast.xml>   # 每个条目的地址都指向发布目标

自检：
  python3 -I Scripts/appcast.py --self-test
"""
import argparse, base64, binascii, plistlib, re, sys, tempfile
import xml.etree.ElementTree as ET
from email.utils import formatdate
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

# 发布目标：这个分支版自己的仓库和分支。App 从这个分支上的 appcast.xml 读更新
REPO = 'Alioun/openbean'
BRANCH = 'master'
REPO_URL = f'https://github.com/{REPO}'
FEED_URL = f'https://raw.githubusercontent.com/{REPO}/{BRANCH}/appcast.xml'

# 上游（imraywang/openbean）发过的版本和构建号。分支版不能再用：同一个版本号会配上上游的发布说明，
# 构建号不比它们大的话，Sparkle 会把分支版的更新当成旧版
UPSTREAM_RELEASES = {'0.2.0': 1, '0.3.0': 2, '0.3.1': 3, '0.3.2': 4, '0.4.0': 5, '0.5.0': 6}
# 上游的 Sparkle 公钥。分支版没有对应的私钥，新编的 App 不能信任它
UPSTREAM_ED_KEYS = {'BjLS2mK2S8UTBjerLJvUbUGQdToKi3/ffYsX/LQp0Kc='}

SPARKLE = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
XML_LANG = '{http://www.w3.org/XML/1998/namespace}lang'
# 发布说明的语言顺序：第一个是挑不到语言时的默认
NOTE_LANGS = ['en', 'zh-Hans']
EMPTY = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{SPARKLE}">
  <channel>
    <title>OpenBean</title>
    <link>{REPO_URL}</link>
    <description>OpenBean updates</description>
    <language>en</language>
  </channel>
</rss>
"""


def dmg_name(version):
    return f'OpenBean-{version}.dmg'


def release_url(version):
    return f'{REPO_URL}/releases/tag/v{version}'


def download_url(version):
    return f'{REPO_URL}/releases/download/v{version}/{dmg_name(version)}'


def remote_matches(url):
    """git 远端地址（https、scp 式 ssh、ssh://）是不是发布目标的仓库；GitHub 的用户名和仓库名不分大小写"""
    m = re.fullmatch(r'(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([^/\s]+/[^/\s]+?)(?:\.git)?/?',
                     (url or '').strip())
    return bool(m) and m.group(1).lower() == REPO.lower()


def read_config(text):
    """App/project.yml 里第一处的版本号、构建号、订阅源、公钥（和 bin/release 以前的 sed | head -1 一样取第一处）"""
    def first(key):
        m = re.search(rf'^ *{key}: *"?([^"\s#]+)"?\s*$', text, re.M)
        return m.group(1) if m else ''
    return {k: first(k) for k in ['MARKETING_VERSION', 'CURRENT_PROJECT_VERSION', 'SUFeedURL', 'SUPublicEDKey']}


def config_errors(cfg):
    """发布前项目配置的问题，没有就是空列表"""
    errors = []
    version, build = cfg['MARKETING_VERSION'], cfg['CURRENT_PROJECT_VERSION']
    feed, key = cfg['SUFeedURL'], cfg['SUPublicEDKey']
    if not version:
        errors.append('App/project.yml 里没有 MARKETING_VERSION')
    elif version in UPSTREAM_RELEASES:
        errors.append(f'版本 {version} 上游发过：MARKETING_VERSION 换一个上游没用过的版本号')
    if not build.isdigit():
        errors.append(f'CURRENT_PROJECT_VERSION 要是整数：{build!r}')
    elif int(build) <= max(UPSTREAM_RELEASES.values()):
        errors.append(f'构建号 {build} 不比上游发过的 {max(UPSTREAM_RELEASES.values())} 大：'
                      '把 CURRENT_PROJECT_VERSION 调大')
    if feed != FEED_URL:
        errors.append(f'SUFeedURL 是 {feed or "（没有）"}，应为发布目标的订阅源 {FEED_URL}')
    if not key:
        errors.append('App/project.yml 里没有 SUPublicEDKey：先生成分支版自己的 Sparkle 密钥，见 docs/DEVELOPMENT.md')
    elif key in UPSTREAM_ED_KEYS:
        errors.append('SUPublicEDKey 是上游的公钥：换成分支版自己的（generate_keys -p），见 docs/DEVELOPMENT.md')
    else:
        try:
            ok = len(base64.b64decode(key, validate=True)) == 32
        except binascii.Error:
            ok = False
        if not ok:
            errors.append(f'SUPublicEDKey 不是 32 字节的 base64 Ed25519 公钥：{key}')
    return errors


def items(text):
    return list(ET.fromstring(text).iter('item'))


def feed_errors(text):
    """appcast 里不指向发布目标的条目"""
    errors = []
    channel_link = ET.fromstring(text).findtext('channel/link')
    if channel_link != REPO_URL:
        errors.append(f'appcast 的 <link> 是 {channel_link}，应为 {REPO_URL}')
    for item in items(text):
        version = item.findtext(f'{{{SPARKLE}}}shortVersionString')
        e = item.find('enclosure')
        url = e.get('url') if e is not None else None
        if url != download_url(version):
            errors.append(f'appcast 里 {version} 的下载地址是 {url}，应为 {download_url(version)}')
        if item.findtext('link') != release_url(version):
            errors.append(f'appcast 里 {version} 的 <link> 不是 {release_url(version)}')
    return errors


def release_errors(text, version, build):
    """新版本和 appcast 里已有条目的冲突：构建号要比已有的都大，版本号不能重复"""
    errors = []
    for item in items(text):
        b = item.findtext(f'{{{SPARKLE}}}version')
        v = item.findtext(f'{{{SPARKLE}}}shortVersionString')
        if b and b.isdigit() and build.isdigit() and int(build) <= int(b):
            errors.append(f'构建号 {build} 不比 appcast.xml 里已有的 {b} 大：把 CURRENT_PROJECT_VERSION 调大')
        if v == version:
            errors.append(f'appcast.xml 里已有版本 {version}：先改 App/project.yml 的 MARKETING_VERSION')
    return errors


def cdata(text):
    """包进 CDATA；内容里的 ]]> 拆开，免得提前结束"""
    return '<![CDATA[' + text.replace(']]>', ']]]]><![CDATA[>') + ']]>'


def description_xml(notes):
    """notes: {语言: Markdown 文本}。按 NOTE_LANGS 的顺序输出，英文在前当默认"""
    if notes and 'en' not in notes:
        raise ValueError('发布说明要有英文（en）：Sparkle 挑不到语言时用第一个，别的语言的用户会看到非英文说明')
    unknown = set(notes) - set(NOTE_LANGS)
    if unknown:
        raise ValueError(f'不认识的发布说明语言：{sorted(unknown)}（支持 {NOTE_LANGS}）')
    out = ''
    for lang in NOTE_LANGS:
        if lang in notes:
            body = notes[lang].strip()
            if not body:
                raise ValueError(f'{lang} 的发布说明是空的')
            out += (f'      <description sparkle:format="markdown" xml:lang="{lang}">'
                    f'{cdata(chr(10) + body + chr(10))}</description>\n')
    return out


def add_item(text, *, version, build, length, signature, min_system='26.0', date=None, notes=None):
    """在 appcast 文本里插入一个新版本，返回新文本。地址由版本号和发布目标算出"""
    # 同一构建号不能出现两次（bin/release 开头也查过，这里再兜底）
    for item in items(text):
        if item.findtext(f'{{{SPARKLE}}}version') == str(build):
            raise ValueError(f'appcast 里已有构建号 {build}')
    v = escape(version)
    item = f"""    <item>
      <title>OpenBean {v}</title>
      <link>{escape(release_url(version))}</link>
      <pubDate>{date or formatdate(localtime=False, usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{v}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(min_system)}</sparkle:minimumSystemVersion>
{description_xml(notes or {})}      <enclosure url={quoteattr(download_url(version))} length="{length}" type="application/octet-stream" sparkle:edSignature={quoteattr(signature)}/>
    </item>
"""
    # 插到第一个 <item> 前；还没有条目就插到 </channel> 前
    at = text.find('    <item>')
    if at < 0:
        at = text.find('  </channel>')
    if at < 0:
        raise ValueError('appcast 格式不认识：找不到 <channel>')
    text = text[:at] + item + text[at:]
    ET.fromstring(text)  # 不合法就抛异常
    return text


def enclosure(text, version):
    """某个版本的 (下载地址, 字节数, 签名)；没有这个版本返回 None"""
    for item in items(text):
        if item.findtext(f'{{{SPARKLE}}}shortVersionString') == version:
            e = item.find('enclosure')
            if e is None:
                return None
            return e.get('url'), int(e.get('length')), e.get(f'{{{SPARKLE}}}edSignature')
    return None


def read_notes(specs):
    """--notes 语言=文件 → {语言: 文本}"""
    notes = {}
    for s in specs or []:
        lang, sep, path = s.partition('=')
        if not sep or not path:
            raise ValueError(f'--notes 的格式是 语言=文件，例如 en=notes.md：{s}')
        notes[lang] = Path(path).read_text()
    return notes


FORK_KEY = base64.b64encode(bytes(range(32))).decode()  # 自检用的假公钥


def self_test():
    # 发布目标：地址都从 REPO 算出，不指向上游
    assert download_url('0.6.0') == 'https://github.com/Alioun/openbean/releases/download/v0.6.0/OpenBean-0.6.0.dmg'
    assert release_url('0.6.0') == 'https://github.com/Alioun/openbean/releases/tag/v0.6.0'
    assert FEED_URL == 'https://raw.githubusercontent.com/Alioun/openbean/master/appcast.xml'
    for good in ['https://github.com/Alioun/openbean.git', 'https://github.com/alioun/OpenBean',
                 'git@github.com:Alioun/openbean.git', 'ssh://git@github.com/Alioun/openbean.git',
                 'https://github.com/Alioun/openbean/']:
        assert remote_matches(good), good
    for bad in ['https://github.com/imraywang/openbean.git', 'git@github.com:imraywang/openbean.git',
                'https://github.com/Alioun/openbean-private.git', 'https://example.com/Alioun/openbean.git',
                'https://github.com/Alioun/openbean.git.evil', '/tmp/openbean.git', '', None]:
        assert not remote_matches(bad), bad

    item_args = dict(version='9.9.9', build=99, length=123, signature='sig==', date='Fri, 13 Nov 2026 00:00:00 GMT')
    # 不带说明：没有 <description>；地址和 Release 页都指向发布目标
    t = add_item(EMPTY, **item_args)
    item = ET.fromstring(t).find('channel/item')
    assert item.find('description') is None
    assert item.findtext('link') == release_url('9.9.9')
    assert enclosure(t, '9.9.9') == (download_url('9.9.9'), 123, 'sig==')
    assert enclosure(t, '1.0') is None
    assert feed_errors(t) == [], feed_errors(t)
    # 带中英说明：英文在前，xml:lang 和 sparkle:format 都在，Markdown 原样保留（含 <、& 和 ]]>）
    en = '## Fixes\n\n- Voice typing no longer stops a recording <it did not start> & more ]]> done'
    zh = '## 修复\n\n- 语音输入不再结束不是它开始的录音'
    t = add_item(EMPTY, **item_args, notes={'zh-Hans': zh, 'en': en})
    ds = ET.fromstring(t).find('channel/item').findall('description')
    assert [d.get(XML_LANG) for d in ds] == ['en', 'zh-Hans'], [d.get(XML_LANG) for d in ds]
    assert all(d.get(f'{{{SPARKLE}}}format') == 'markdown' for d in ds)
    assert ds[0].text.strip() == en and ds[1].text.strip() == zh
    # 新条目插在最前面，旧条目保留
    t2 = add_item(t, **{**item_args, 'version': '9.9.10', 'build': 100})
    assert [i.findtext(f'{{{SPARKLE}}}version') for i in items(t2)] == ['100', '99']
    # 拒绝：重复构建号、只有中文、不认识的语言、空说明
    for bad in [dict(**item_args), dict(**{**item_args, 'build': 100}, notes={'zh-Hans': zh}),
                dict(**{**item_args, 'build': 100}, notes={'en': en, 'fr': 'x'}),
                dict(**{**item_args, 'build': 100}, notes={'en': '  '})]:
        try:
            add_item(t, **bad)
        except ValueError:
            continue
        raise AssertionError(f'应当拒绝：{bad}')

    # 订阅源里有上游的条目或上游的 <link> 要报出来
    upstream = t.replace('github.com/Alioun/', 'github.com/imraywang/')
    assert len(feed_errors(upstream)) == 3, feed_errors(upstream)
    # 已有条目：构建号要更大，版本号不能重复
    assert release_errors(t2, '9.9.11', '101') == []
    assert len(release_errors(t2, '9.9.9', '101')) == 1
    assert len(release_errors(t2, '9.9.11', '100')) == 1

    # 项目配置
    def cfg(**kw):
        base = {'MARKETING_VERSION': '0.6.0', 'CURRENT_PROJECT_VERSION': '7', 'SUFeedURL': FEED_URL,
                'SUPublicEDKey': FORK_KEY}
        return {**base, **kw}
    assert config_errors(cfg()) == []
    for bad in [dict(MARKETING_VERSION='0.5.0'), dict(MARKETING_VERSION=''), dict(CURRENT_PROJECT_VERSION='6'),
                dict(CURRENT_PROJECT_VERSION='7a'), dict(SUFeedURL=FEED_URL.replace('Alioun', 'imraywang')),
                dict(SUFeedURL=''), dict(SUPublicEDKey=''), dict(SUPublicEDKey=next(iter(UPSTREAM_ED_KEYS))),
                dict(SUPublicEDKey='not-a-key'), dict(SUPublicEDKey=base64.b64encode(b'x' * 31).decode())]:
        assert len(config_errors(cfg(**bad))) == 1, (bad, config_errors(cfg(**bad)))
    yml = (f'settings:\n  base:\n    MARKETING_VERSION: "0.6.0"\n    # SUPublicEDKey: {next(iter(UPSTREAM_ED_KEYS))}\n'
           f'    CURRENT_PROJECT_VERSION: "7"\ntargets:\n  A:\n    info:\n      properties:\n'
           f'        SUFeedURL: {FEED_URL}\n        SUPublicEDKey: {FORK_KEY}\n'
           f'  B:\n    settings:\n      base:\n        CURRENT_PROJECT_VERSION: "1"\n')
    assert read_config(yml) == cfg(), read_config(yml)

    # 读文件
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / 'en.md'
        p.write_text(en)
        assert read_notes([f'en={p}']) == {'en': en}

    # 仓库里的文件：订阅源只指向发布目标；App 读的订阅源是发布目标的，也不信任上游公钥
    root = Path(__file__).resolve().parent.parent
    real = root / 'appcast.xml'
    if real.exists():
        assert feed_errors(real.read_text()) == [], feed_errors(real.read_text())
    project = root / 'App/project.yml'
    if project.exists():
        c = read_config(project.read_text())
        assert c['SUFeedURL'] == FEED_URL, c['SUFeedURL']
        assert c['SUPublicEDKey'] not in UPSTREAM_ED_KEYS, 'App/project.yml 里还是上游的 SUPublicEDKey'
    plist = root / 'App/OpenBean/Info.plist'
    if plist.exists():
        info = plistlib.loads(plist.read_bytes())
        assert info.get('SUFeedURL') == FEED_URL, info.get('SUFeedURL')
        assert info.get('SUPublicEDKey') not in UPSTREAM_ED_KEYS, 'Info.plist 里还是上游的 SUPublicEDKey'
    print('appcast.py 自检通过')


def check(errors):
    """把每个问题写到 stderr；有问题就退出 1"""
    for e in errors:
        print(f'✗ {e}', file=sys.stderr)
    if errors:
        sys.exit(1)


def main():
    cmd, args = sys.argv[1:2], sys.argv[2:]
    if cmd == ['--self-test']:
        return self_test()
    if cmd == ['--target']:
        print(f'{REPO}\t{BRANCH}\t{FEED_URL}')
        return
    if cmd == ['--download-url']:
        if len(args) != 1:
            sys.exit('用法：appcast.py --download-url <版本号>')
        print(download_url(args[0]))
        return
    if cmd == ['--check-remote']:
        urls = sys.stdin.read().splitlines()
        sys.exit(0 if len(urls) == 1 and remote_matches(urls[0]) else 1)
    if cmd in (['--config'], ['--preflight']):
        if len(args) != (1 if cmd == ['--config'] else 2):
            sys.exit('用法：appcast.py --config <project.yml> | --preflight <appcast.xml> <project.yml>')
        c = read_config(Path(args[-1]).read_text())
        errors = config_errors(c)
        if cmd == ['--preflight'] and Path(args[0]).exists():
            text = Path(args[0]).read_text()
            errors += feed_errors(text) + release_errors(text, c['MARKETING_VERSION'], c['CURRENT_PROJECT_VERSION'])
        check(errors)
        print(f"{c['MARKETING_VERSION']}\t{c['CURRENT_PROJECT_VERSION']}\t{c['SUPublicEDKey']}")
        return
    if cmd == ['--check-feed']:
        if len(args) != 1:
            sys.exit('用法：appcast.py --check-feed <appcast.xml>')
        check(feed_errors(Path(args[0]).read_text()))
        return
    if cmd == ['--enclosure']:
        if len(args) != 2:
            sys.exit('用法：appcast.py --enclosure <appcast.xml> <版本号>')
        r = enclosure(Path(args[0]).read_text(), args[1])
        if r is None:
            sys.exit(f'appcast 里没有版本 {args[1]}')
        print('\t'.join(map(str, r)))
        return
    a = argparse.ArgumentParser()
    a.add_argument('src')
    a.add_argument('out')
    a.add_argument('--version', required=True)
    a.add_argument('--build', required=True, type=int)
    a.add_argument('--length', required=True, type=int)
    a.add_argument('--signature', required=True)
    a.add_argument('--min-system', default='26.0')
    a.add_argument('--date', help='RFC 822 时间，默认现在')
    a.add_argument('--notes', action='append', metavar='语言=文件',
                   help=f'Markdown 发布说明，可给多次；语言 {NOTE_LANGS}，要有 en')
    args = a.parse_args()
    src = Path(args.src)
    try:
        notes = read_notes(args.notes)
        text = add_item(src.read_text() if src.exists() else EMPTY, version=args.version, build=args.build,
                        length=args.length, signature=args.signature, min_system=args.min_system,
                        date=args.date, notes=notes)
    except ValueError as e:
        sys.exit(str(e))
    Path(args.out).write_text(text)
    langs = '、'.join(l for l in NOTE_LANGS if l in notes)
    print(f'appcast：{args.version} ({args.build}) → {args.out}' + (f'，发布说明：{langs}' if langs else '，没有发布说明'))


if __name__ == '__main__':
    main()
