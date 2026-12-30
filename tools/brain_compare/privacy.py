from pathlib import Path as P
import re,json,sys,time,os,hashlib
def clean(s):
 s=re.sub(r'\]\([^\n)]*(?=\n|$)','][链接截断]',s)
 s=re.sub(r'\[\[[^\n\]]*(?=\n|$)','[笔记截断]',s)
 s=re.sub(r'(?i)\]\([^\n)]{1,600}\)','][链接]',s)
 s=re.sub(r'(?i)\[\[[^\n\]]{1,400}\]\]','[笔记]',s)
 s=re.sub(r'(?i)(?:[\w.\-]+/){2,}[\w.%\-/]+','[路径]',s)
 s=re.sub(r'(?i)\b(?:minxu23|minxu)\b','[本机用户]',s)
 s=re.sub(r'(?i)(?<!\w)[^，。\s]*?\.(?:markdown|md|pdf|mp3|wav|mov|png|jpeg|heic)\b','[文件]',s)
 s=re.sub(r'(?i)https?://[^\s\]\)）>"]+','[链接]',s)
 s=re.sub(r'(?i)(?:/Users/|/private/|file://|obsidian://)[^\s\]]+','[本机]',s)
 s=re.sub(r'(?i)[a-zA-Z0-9_.+-]+@[a-zA-Z0-9_-]+\.[a-zA-Z]+','[邮箱]',s)
 s=re.sub(r'\b1[3-9]\d{9}\b','[号码]',s)
 s=re.sub(r'(?i)(?:sk-|ghp_|github_pat_|bearer\s+)[a-zA-Z0-9_-]{12,}','[已隐去]',s)
 if re.search(r'(?i)password\s*[:=]|private key|api[_-]?key\s*[:=]|/Users/|\.ssh/',s):raise ValueError("sensitive pattern")
 return s
def scrub(s):
 s=re.sub(r'(?i)(?:[a-z][a-z0-9+.\-]*)?://[^\s\]）>，。]*','[链接]',s)
 s=re.sub(r'(?:信息|播客|会议|剪藏|论文)/[^\s，。]*','[本机]',s)
 s=re.sub(r'(?i)(?:file:/{1,3}|(?:^|[\s("\[《])(?:\.{1,2}|~)?/|obsidian://|(?:[a-z]:\\|\\\\[a-z0-9_.-]+\\)|(?:attachments?|assets|images?|\.obsidian)/)[^\n，。；\])》]*','[路径]',s,flags=re.M)
 s=re.sub(r'(?i)(?:~/|/(?:Users|Volumes|private|home|tmp|var|etc|opt)/|[a-z]:[/\\])[^\s，。；\])》]*','[本机]',s)
 s=clean(s)
 s=re.sub(r'(?i)(?:minxu23|minxu|/Users/|/private/|\.ssh/|(?:\+?86[\s-]?)?1[3-9]\d{9}|[a-z0-9_-]{45,})','[隐去]',s)
 return s
