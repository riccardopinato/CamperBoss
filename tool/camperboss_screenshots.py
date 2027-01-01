"""Exact current-main CamperBoss real screenshot capture. Disposable emulator only."""
import argparse, hashlib, json, os, re, struct, subprocess, time, unittest, zlib
import xml.etree.ElementTree as ET
from pathlib import Path
BASE='0452a047279c7031f32dfa8eda4b893e381203d8'
BRANCH='refs/heads/ci/camperboss-screenshots-20270101'
PATHS={'.github/workflows/camperboss-screenshots.yml','tool/camperboss_screenshots.py'}
PKG='com.camperboss.camperboss'
SIZE=(1080,1920)
SHOTS=['01-cockpit.png','02-viaggi.png','03-camper.png','04-profilo.png','05-manutenzione.png']
ERRORS=('Dati del cockpit non disponibili.','Profilo del mezzo non disponibile.','Storico manutenzione non disponibile.','Operazione di backup non riuscita','Riprova','consent required','test ad','AdChoices')
def require(value,msg):
    if not value: raise RuntimeError(msg)
def run(*a,timeout=30,check=True):
    return subprocess.run(a,capture_output=True,timeout=timeout,check=check)
def git(*a): return run("git",*a).stdout.decode().strip()
def sha(b): return hashlib.sha256(b).hexdigest()
def norm(s): return " ".join(s.split()).casefold()
def scope():
    e=os.environ
    source=e.get("GITHUB_SHA","")
    require(e.get("GITHUB_REPOSITORY")=="riccardopinato/CamperBoss"
            and e.get("GITHUB_EVENT_NAME")=="push" and e.get("GITHUB_REF")==BRANCH
            and re.fullmatch(r"[a-f0-9]{40}",source) and git("rev-parse","HEAD")==source,
            "exact branch/head/event required")
    require(git("rev-parse","HEAD^")==BASE and len(git("rev-list","--parents","-n","1","HEAD").split())==2,
            "exact one-parent main baseline required")
    require(set(git("diff","--name-only",BASE,source).splitlines())==PATHS,
            "additional paths forbidden")
    require(set(git("diff","--name-status",BASE,source).splitlines())=={"A\t"+p for p in PATHS},
            "only new screenshot-only files allowed")
    for path in sorted(PATHS):
        entry=git("ls-tree",source,"--",path)
        require(re.fullmatch(r"100644 blob [a-f0-9]{40}\t"+re.escape(path),entry),
                "only regular non-executable source files admitted")

def nodes(xml):
    result=[]
    for n in ET.fromstring(xml).iter("node"):
        if n.get("package")!=PKG or n.get("visible-to-user")=="false": continue
        coords=list(map(int,re.findall(r"-?\d+",n.get("bounds",""))))
        if len(coords)!=4: continue
        l,t,r,b=coords
        l,t,r,b=max(l,0),max(t,0),min(r,SIZE[0]),min(b,SIZE[1])
        if l>=r or t>=b: continue
        a={norm(v) for key in ("text","content-desc") for v in n.get(key,"").splitlines() if v.strip()}
        checked={"true":True,"false":False}.get(n.get("checked")) if n.get("checkable")=="true" else None
        result.append((a,((l+r)//2,(t+b)//2),n.get("clickable")=="true" and n.get("enabled")!="false",checked))
    return result
def labels(n): return set().union(*(row[0] for row in n))
def seen(n,s,partial=False):
    return any(norm(s) in v for v in labels(n)) if partial else norm(s) in labels(n)
def point(n,s):
    p={pt for text,pt,active,_ in n if active and norm(s) in text}
    return next(iter(p)) if len(p)==1 else None

def clean(n): return bool(labels(n)) and not any(seen(n,e,True) for e in ERRORS)
def all_seen(n,*strings): return clean(n) and all(seen(n,s) for s in strings)
def home(n): return all_seen(n,'Cockpit camper','Configurazione guidata','Home','Viaggi','Camper','Altro')
def trips(n): return all_seen(n,'Viaggi','Pianificatore viaggio','Checklist','Diario di viaggio','Home','Camper')
def vehicle(n): return all_seen(n,'Il mio camper','Profilo mezzo','Documenti del mezzo','Manutenzione','Home','Viaggi')
def profile(n): return all_seen(n,'Il mio camper','Nessun profilo del mezzo salvato','LOCALE','Dimensioni')
def maintenance(n): return all_seen(n,'Manutenzione','Tieni traccia di interventi, intervalli e scadenze reali.','Interventi','In scadenza','Costi','Aggiungi intervento','Nessun intervento registrato')
def validate_png(raw):
    require(raw.startswith(b"\x89PNG\r\n\x1a\n") and 45<=len(raw)<=8*1024*1024,
            "PNG size/signature rejected")
    pos=8; bpp=None; ended=False; phase="header"; anc=set(); compressed=bytearray()
    allowed={b"sRGB": lambda b: len(b)==1 and b[0]<=3,
             b"gAMA": lambda b:b==struct.pack(">I",45455),
             b"cHRM": lambda b:b==struct.pack(">8I",31270,32900,64000,33000,30000,60000,15000,6000)}
    while pos<len(raw):
        require(pos+12<=len(raw),"truncated PNG chunk")
        length=struct.unpack_from(">I",raw,pos)[0];end=pos+12+length
        require(end<=len(raw),"truncated PNG payload")
        name=raw[pos+4:pos+8];payload=raw[pos+8:end-4]
        require(zlib.crc32(name+payload)&0xffffffff==struct.unpack_from(">I",raw,end-4)[0],"PNG CRC")
        if name==b"IHDR":
            require(phase=="header" and length==13,"invalid PNG header ordering")
            w,h,depth,typ,comp,filt,interlace=struct.unpack(">IIBBBBB",payload)
            require((w,h)==SIZE and depth==8 and typ in (2,6) and comp==filt==interlace==0,"unexpected PNG encoding")
            bpp=3 if typ==2 else 4;phase="ancillary"
        elif name in allowed:
            require(phase=="ancillary" and name not in anc and allowed[name](payload),
                    "unapproved or malformed PNG color metadata")
            anc.add(name)
        elif name==b"IDAT":
            require(phase in ("ancillary","data") and bpp is not None,"invalid PNG IDAT order")
            compressed.extend(payload);phase="data"
        elif name==b"IEND":
            require(phase=="data" and length==0 and end==len(raw),"PNG IEND or trailing bytes")
            ended=True;phase="end"
        else:
            raise RuntimeError("unapproved PNG chunk; possible private metadata")
        pos=end
    require(ended and bpp and compressed,"PNG payload missing")
    stride=SIZE[0]*bpp+1;expected=stride*SIZE[1];codec=zlib.decompressobj()
    decoded=codec.decompress(compressed,expected+1)
    require(codec.eof and not codec.unused_data and not codec.unconsumed_tail
        and len(decoded)==expected and all(decoded[i]<=4 for i in range(0,expected,stride)),
        "invalid PNG scanlines")

def installed_identity(dump):
    codes=re.findall(r"(?m)^\s*versionCode=(\S+)(?:\s|$)",dump)
    names=re.findall(r"(?m)^\s*versionName=(\S+)\s*$",dump)
    return codes==['19'] and names==['0.2.3']
def complete_shots(shots):
    return set(shots)==set(SHOTS) and len({sha(raw) for raw in shots.values()})==len(SHOTS)
def capture():
    print('STAGE scope',flush=True);scope()
    apk=Path('build/app/outputs/flutter-apk/app-debug.apk')
    require(apk.is_file(),'missing ephemeral debug APK')
    sdk=Path(os.environ['ANDROID_HOME'])
    aapt=sorted(sdk.glob('build-tools/*/aapt'),key=lambda p:tuple(map(int,re.findall(r'\d+',p.parent.name))))[-1]
    badging=run(str(aapt),'dump','badging',str(apk)).stdout.decode()
    require(re.search(r"(?m)^package: name='com.camperboss.camperboss' versionCode='19' versionName='0.2.3'",badging)
        and 'application-debuggable' in badging and re.search(r"(?m)^native-code:.*'x86_64'",badging),'unexpected debug identity')
    signer=run(str(aapt.with_name('apksigner')),'verify','--print-certs',str(apk)).stdout.decode()
    require('CN=Android Debug' in signer and signer.count('certificate SHA-256 digest:')==1,'not sole debug signer')
    serial=run('adb','get-serialno').stdout.decode().strip()
    require(re.fullmatch(r'emulator-\d+',serial),'not emulator')
    def adb(*a,timeout=30,check=True): return run('adb','-s',serial,*a,timeout=timeout,check=check)
    def shell(*a,timeout=30): return adb('shell',*a,timeout=timeout).stdout.decode(errors='replace').strip()
    def emulator():
        return (shell('getprop','ro.kernel.qemu')=='1' or shell('getprop','ro.boot.qemu')=='1') and shell('getprop','ro.build.version.sdk')=='35' and shell('getprop','ro.product.cpu.abi')=='x86_64' and run('adb','get-serialno').stdout.decode().strip()==serial
    print('STAGE fresh emulator',flush=True)
    require(emulator(),'unexpected emulator identity')
    require(f'package:{PKG}' not in shell('pm','list','packages',PKG).splitlines(),'pre-existing target app')
    shell('cmd','connectivity','airplane-mode','enable');shell('svc','wifi','disable');shell('svc','data','disable')
    def offline():
        return (shell('settings','get','global','airplane_mode_on')=='1' and shell('settings','get','global','wifi_on') in ('0','3')
            and shell('settings','get','global','mobile_data')=='0' and bool(re.search(r'(?im)^\s*Wifi is disabled\s*$',shell('cmd','wifi','status')))
            and bool(re.search(r'(?im)^\s*Active default network: (none|null)\s*$',shell('dumpsys','connectivity'))))
    for _ in range(25):
        if offline():
            time.sleep(1)
            if offline():break
        time.sleep(1)
    else: raise RuntimeError('initial stable offline boundary not verified')
    def network():
        require(offline(),'offline lost');time.sleep(1);require(offline(),'offline not stable')
    print('STAGE display',flush=True)
    shell('wm','size','1080x1920');shell('wm','density','360')
    shell('settings','put','system','font_scale','1.0');shell('settings','put','system','accelerometer_rotation','0');shell('settings','put','system','user_rotation','0')
    shell('cmd','uimode','night','no')
    def display():
        require(bool(re.search(r'(?m)^Override size: 1080x1920\s*$',shell('wm','size'))) and bool(re.search(r'(?m)^Override density: 360\s*$',shell('wm','density')))
            and float(shell('settings','get','system','font_scale'))==1.0 and shell('settings','get','system','accelerometer_rotation')=='0' and shell('settings','get','system','user_rotation')=='0','unexpected viewport')
    display()
    shell('input','keyevent','KEYCODE_WAKEUP');shell('wm','dismiss-keyguard')
    print('STAGE install',flush=True);network();require(emulator(),'emulator changed')
    adb('install',str(apk),timeout=180);network();require(emulator(),'emulator changed')
    require(installed_identity(shell('dumpsys','package',PKG)),'installed package version mismatch')
    # No permissions granted, no personal accounts, no fixture databases; actual fresh app state only.
    print('STAGE launch',flush=True)
    shell('am','start','-W','-a','android.intent.action.MAIN','-c','android.intent.category.LAUNCHER','-n',PKG+'/.MainActivity',timeout=90)
    network();display();pid=shell('pidof',PKG);require(pid.isdigit(),'unique process absent')
    def front():
        windows=shell('dumpsys','window','windows')
        matches=re.findall(r'(?m)^\s*mCurrentFocus=Window\{[^\n]*?\bu\d+\s+([^/\s}]+)/([^\s}]+)\}',windows)
        return shell('pidof',PKG)==pid and len(matches)==1 and matches[0] in ((PKG,'.MainActivity'),(PKG,PKG+'.MainActivity'))
    def fresh():
        if not front():return None
        p=f'/data/local/tmp/camper-shot-{time.monotonic_ns()}.xml'
        try:
            r=adb('shell','uiautomator','dump',p,check=False,timeout=18)
            if r.returncode or not re.search(rb'dumped to:\s*'+re.escape(p.encode())+rb'(?=\s|$)',r.stdout+r.stderr):return None
            xml=adb('exec-out','cat',p,check=False)
            if xml.returncode or not xml.stdout or not front():return None
            return nodes(xml.stdout)
        except (ET.ParseError,subprocess.TimeoutExpired):return None
        finally: adb('shell','rm','-f',p,check=False)
    def wait(stage,predicate,seconds=75):
        print('STAGE '+stage,flush=True)
        until=time.monotonic()+seconds;samples=0
        while time.monotonic()<until:
            n=fresh()
            if n:
                samples+=1
                if predicate(n):return n
            time.sleep(1)
        print('CAM_DIAGNOSTIC',json.dumps({'stage':stage,'fresh_samples':samples,'front':front()}),flush=True)
        raise RuntimeError('required UI state absent: '+stage)
    def tap(name):
        n=wait('target '+name,lambda x:point(x,name) is not None)
        x,y=point(n,name);shell('input','tap',str(x),str(y))
    def seek(name):
        for i in range(5):
            n=fresh()
            if n and point(n,name):return
            require(front(),'unexpected foreground on scroll')
            shell('input','swipe','540','1550','540','500','450');time.sleep(1)
        wait('scroll target '+name,lambda x:point(x,name) is not None,10)
    # Choose real language settings through the production UI if emulator starts English.
    n=wait('initial language',lambda x:home(x) or all_seen(x,'Camper cockpit','Guided setup','Home','Trips','More'))
    if not home(n):
        tap('More');seek('Language');tap('Language')
        wait('language picker',lambda x:all_seen(x,'Language','Italiano'))
        tap('Italiano');wait('Italian picker',lambda x:all_seen(x,'Lingua','Italiano'))
        shell('input','keyevent','4');wait('Italian more',lambda x:seen(x,'Altro') and seen(x,'Home'))
        tap('Home')
    shots={}
    def shot(name,stage,predicate):
        print('STAGE screenshot '+stage,flush=True)
        before=wait(stage,predicate)
        network();display();require(emulator(),'changed emulator')
        raw=adb('exec-out','screencap','-p').stdout
        validate_png(raw)
        after=fresh();network();display();require(emulator(),'changed emulator')
        require(after and predicate(after) and labels(before)==labels(after),'screen changed during capture')
        shots[name]=raw
    shot(SHOTS[0],'cockpit',home)
    tap('Viaggi');shot(SHOTS[1],'viaggi',trips)
    tap('Camper');shot(SHOTS[2],'camper',vehicle)
    tap('Profilo mezzo');shot(SHOTS[3],'profilo',profile)
    shell('input','keyevent','4');wait('return camper',vehicle)
    seek('Manutenzione');tap('Manutenzione');shot(SHOTS[4],'manutenzione',maintenance)
    network();display();require(emulator(),'final emulator identity')
    require(complete_shots(shots),'incomplete or duplicate screenshot set')
    out=Path('build/camperboss-screenshots')
    require(not out.exists(),'unexpected capture dir')
    out.mkdir(parents=True)
    for name in SHOTS:(out/name).write_bytes(shots[name])
    require({x.name for x in out.iterdir()}==set(SHOTS),'unexpected output paths')
    print('PASS: five authentic PNGs captured',flush=True)
def selftest():
    def n(*strings):return [({norm(s)},(10,10),True,None) for s in strings]
    class Tests(unittest.TestCase):
        def test_home(self):
            self.assertTrue(home(n('Cockpit camper','Configurazione guidata','Home','Viaggi','Camper','Altro')))
            self.assertFalse(home(n('Cockpit camper','Home','Viaggi','Camper','Altro')))
        def test_clean(self):
            self.assertFalse(clean(n('Dati del cockpit non disponibili.','Cockpit camper')))
        def test_unique(self):
            self.assertIsNotNone(point(n('Camper'),'Camper'))
            self.assertIsNone(point(n('Camper'),'Viaggi'))
        def test_profile(self):
            self.assertFalse(profile(n('Il mio camper','Profilo mezzo','Documenti del mezzo')))
            self.assertTrue(profile(n('Il mio camper','Nessun profilo del mezzo salvato','LOCALE','Dimensioni')))
        def test_installed_identity(self):
            self.assertTrue(installed_identity('  versionCode=19 minSdk=23 targetSdk=36\n  versionName=0.2.3\n'))
            for v in ('versionCode=190\nversionName=0.2.3','versionCode=19\nversionName=0.2.30','versionCode=19\nversionName=0.2.3\nversionCode=18','versionCode=19'):
                self.assertFalse(installed_identity(v))
        def test_complete_distinct(self):
            s={k: bytes([i]) for i,k in enumerate(SHOTS)}
            self.assertTrue(complete_shots(s))
            s[SHOTS[1]]=s[SHOTS[0]]
            self.assertFalse(complete_shots(s))
            del s[SHOTS[1]]
            self.assertFalse(complete_shots(s))
        def test_png(self):
            def chunk(k,v):return struct.pack('>I',len(v))+k+v+struct.pack('>I',zlib.crc32(k+v)&0xffffffff)
            header=chunk(b'IHDR',struct.pack('>IIBBBBB',1080,1920,8,2,0,0,0))
            data=chunk(b'IDAT',zlib.compress(bytes((1080*3+1)*1920)))
            tail=chunk(b'IEND',b'')
            sig=b'\x89PNG\r\n\x1a\n'
            validate_png(sig+header+data+tail)
            for raw in (sig+header+chunk(b'tEXt',b'foo')+data+tail,sig+header+data+tail+b'x',sig+header+data[:-1]+tail):
                with self.assertRaises(RuntimeError):validate_png(raw)
    result=unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(Tests))
    require(result.wasSuccessful(),'self-test failed')
if __name__=='__main__':
    parser=argparse.ArgumentParser()
    group=parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--scope',action='store_true');group.add_argument('--self-test',action='store_true');group.add_argument('--capture',action='store_true')
    args=parser.parse_args()
    if args.scope:scope()
    elif args.self_test:selftest()
    else:capture()
