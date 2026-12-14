#!/usr/bin/python3 -I
import hashlib, os, shutil, subprocess, tempfile, time
from pathlib import Path
BASE=Path('/var/lib/rdnet-xui-recovery')
LIVE=Path('/usr/local/x-ui/x-ui')
HASH='278d1ff2cb2db18863217c329b21a03abbaa0976700ec3696a84c67a067dbd89'
def sha(p):
    with p.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()
def ctl(*args):
    return subprocess.check_output(['systemctl',*args,'x-ui.service'],text=True).strip()
def failed():
    return ctl('show','-p','ActiveState','--value')=='failed' and ctl('show','-p','UnitFileState','--value')=='enabled'
def recover():
    if not failed(): return
    stamp=BASE/'last'
    if stamp.exists() and time.time()-stamp.stat().st_mtime<3600: return
    good=BASE/'verified'
    if sha(good)!=HASH: raise RuntimeError('Reference checksum failed')
    if LIVE.is_symlink() or not LIVE.is_file(): raise RuntimeError('Unexpected executable path')
    digest=sha(LIVE)
    if digest!=HASH:
        if LIVE.stat().st_size!=good.stat().st_size: raise RuntimeError('Different release size, manual review required')
        with LIVE.open('rb') as a,good.open('rb') as b:
            if a.read(8192)!=b.read(8192): raise RuntimeError('Different build, manual review required')
            changed=sum(part!=b.read(4096) for part in iter(lambda:a.read(4096),b''))
        if changed>32: raise RuntimeError('Extensive changes, manual review required')
        if shutil.disk_usage(LIVE.parent).free<350*1024**2: raise RuntimeError('Insufficient disk space')
        with tempfile.TemporaryDirectory(dir=LIVE.parent) as d:
            tmp=Path(d)/'replacement'
            shutil.copyfile(good,tmp)
            tmp.chmod(0o755)
            if sha(tmp)!=HASH: raise RuntimeError('Staging failed')
            shutil.copyfile(LIVE,BASE/'previous.bin')
            if not failed() or sha(LIVE)!=digest: return
            os.replace(tmp,LIVE)
            print('Restored verified x-ui; changed pages:',changed,flush=True)
    if not failed() or sha(LIVE)!=HASH: return
    stamp.touch()
    ctl('reset-failed')
    ctl('start')
    for _ in range(15):
        time.sleep(2)
        if ctl('show','-p','ActiveState','--value')=='active' and subprocess.check_output(['ss','-Hlnpt','sport = :2053']).find(b'xray')>=0:
            print('x-ui active and Xray listening on 2053')
            return
    raise RuntimeError('Recovery not confirmed; retry limited to once per hour')
if __name__=='__main__': recover()
