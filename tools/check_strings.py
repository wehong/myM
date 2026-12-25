import re,sys
HAN=re.compile('[\uac00-\ud7a3]')
def scan(s):
    """Return list of (start,end,has_interp,depth) for string literals (single-line)."""
    out=[];i=0;n=len(s)
    def parse_string(i,depth):
        # s[i]=='"' ; returns end index after closing quote
        start=i;i+=1;interp=False
        while i<n:
            c=s[i]
            if c=='\\':
                if i+1<n and s[i+1]=='(':
                    interp=True;i+=2;p=1
                    while i<n and p>0:
                        if s[i]=='"':
                            i=parse_string(i,depth+1);continue
                        if s[i]=='(':p+=1
                        elif s[i]==')':p-=1
                        i+=1
                    continue
                i+=2;continue
            if c=='"':
                out.append((start,i+1,interp,depth));return i+1
            if c=='\n': raise Exception('newline in string at %d'%start)
            i+=1
        return i
    while i<n:
        if s.startswith('//',i):
            j=s.find('\n',i);i=n if j<0 else j;continue
        if s.startswith('/*',i):
            j=s.find('*/',i);i=j+2;continue
        if s.startswith('"""',i):
            j=s.find('"""',i+3);out.append((i,j+3,'multi',0));i=j+3;continue
        if s[i]=='"':
            i=parse_string(i,0);continue
        i+=1
    return out
def unesc(v):
    out='';i=0
    while i<len(v):
        if v[i]=='\\':
            c=v[i+1];out+={'n':'\n','t':'\t','"':'"','\\':'\\',"'":"'"}.get(c,c);i+=2
        else: out+=v[i];i+=1
    return out
def keys(path='.'):
    ks=[]
    for f in sorted(glob.glob(path+'/*.swift')):
        s=open(f).read()
        for a,b,interp,d in scan(s):
            pre=s[max(0,a-3):a]
            if (pre.endswith('L(') or pre.endswith('LF(')) and interp in (False,'multi'):
                lit=s[a:b]
                if lit.startswith('"""'):
                    lines=lit[3:-3].split('\n')[1:]
                    ind=len(lines[-1])
                    v='\n'.join(l[ind:] for l in lines[:-1])
                else: v=unesc(lit[1:-1])
                if v not in ks: ks.append(v)
    return ks

# 사용법: python3 tools/check_strings.py
# 소스의 L("…")·LF("…") 키와 Resources/en.lproj/Localizable.strings를 비교해
# 영어 번역이 빠진 문구, 더 이상 쓰지 않는 문구, %@ 개수가 다른 문구를 알려 준다.
import os,sys,glob
if __name__=='__main__':
    root=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    src=keys(os.path.join(root,'Sources/myM'))
    text=open(os.path.join(root,'Resources/en.lproj/Localizable.strings'),encoding='utf-8').read()
    pair=re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";',re.M)
    en={unesc(a):unesc(b) for a,b in pair.findall(text)}
    spec=re.compile(r'%(?:\d\$)?@')
    missing=[k for k in src if k not in en]
    unused=[k for k in en if k not in src]
    bad=[k for k in src if k in en and len(spec.findall(k))!=len(spec.findall(en[k]))]
    for title,items in (('영어 번역 없음',missing),('쓰지 않는 문구',unused),('%@ 개수 다름',bad)):
        print(f'{title}: {len(items)}')
        for k in items: print('  ',repr(k))
    print(f'문구 {len(src)}개 확인')
    sys.exit(1 if missing or bad else 0)
