# 사용법: python3 tools/make_ko_strings.py
# 소스의 L("…")·LF("…") 키로 Resources/ko.lproj/Localizable.strings(원문 그대로)를 다시 만든다.
import os,sys
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from check_strings import keys
root=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
def esc(s): return s.replace('\\','\\\\').replace('"','\\"').replace('\n','\\n')
lines=['/* myM 한국어 화면 문구. 원문과 같다.',
       '   이 파일이 없으면 한국어 Mac에서도 빠진 문구가 개발 언어(영어)로 나올 수 있어 그대로 둔다.',
       '   en.lproj와 함께 tools/make_ko_strings.py로 다시 만든다. */','']
# '#설명:문구' 꼴의 키는 같은 한국어가 영어로는 달라지는 경우다 (메뉴 '이동' = Go, 작업 '이동' = Move).
# 한국어 값은 ':' 뒤의 문구다.
for k in keys(os.path.join(root,'Sources/myM')):
    v = k.split(':', 1)[1] if k.startswith('#') and ':' in k else k
    lines.append(f'"{esc(k)}" = "{esc(v)}";')
open(os.path.join(root,'Resources/ko.lproj/Localizable.strings'),'w',encoding='utf-8').write('\n'.join(lines)+'\n')
print(f'{len(lines)-4}개 문구')
