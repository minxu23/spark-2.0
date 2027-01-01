def arr(x):return {'type':'array','items':x}
def obj(**kw):return {'type':'object','properties':kw,'required':list(kw),'additionalProperties':False}
def enum(*vals):return {'type':'string','enum':list(vals)}
string={'type':'string'}
integer={'type':'integer'}
kind=enum('事实','观点','假设')
statement=obj(kind=kind,text=string,evidence=arr(integer))
edit=obj(id=string,replacement=statement)
def form(stage,p):
 if stage=='生成摘要' and '导读局部校对。' in p:return obj(edits=arr(obj(id=string,before=string,after=string)))
 if stage in ['精读原文','独立寻找反证']:return arr(string) if '合计不超过4000字' in p else arr(integer)
 if stage=='分章撰写':return obj(title=string,rows=arr(statement))
 if stage=='生成摘要':return obj(title=string,summary=arr(obj(kind=kind,text=string,claims=arr(string))),insights=arr(obj(title=string,kind=kind,text=string,claims=arr(string))))
 if stage=='核验原文和推论' and '"part"' in p:
  fields=dict(claim=string,part=integer,verdict=enum('pass','revise'),reason=string)
  if '"witnesses"' in p:return obj(checks=arr(obj(**fields,witnesses=arr(obj(group=integer,source=string,basis=string)))))
  if '"basis"' in p:fields.update(evidence=integer,basis=string)
  if 'sets 字段' in p:fields.update(sets=arr(arr(obj(evidence=integer,basis=string))))
  return arr(obj(**fields))
 if stage in ['核验原文和推论','复查修订']:return arr(obj(id=string,verdict=enum('pass','revise'),reason=string))
 if stage=='修订争议段落':return obj(title=string,edits=arr(edit)) if '"edits"' in p else arr(edit)
 if stage=='交叉审阅' and '"targets"' in p:return obj(status=enum('pass','revise','hold'),reason=string,chapters=arr(integer),targets=arr(string))
 if stage=='交叉审阅':return obj(status=enum('pass','revise','hold'),reason=string,chapters=arr(integer))
 raise ValueError(stage)
def choose(stage,p):
 gap=obj(question=string,terms=arr(string))
 if not stage:
  if '跨轮复核' in p or '找回可能遗漏' in p:return arr(integer)
  if 'picks' in p:
   pick=obj(id=integer,part=integer,topic=integer,origin=enum('原始实验','作者陈述','二手转述','观点','假设'),direction=enum('支持','边界','反证'),reason=string,quotes=arr(string),sourceKey=string)
   return obj(picks=arr(pick),next=arr(gap))
  return arr(gap)
 if stage=='独立寻找反证' and '独立反证登记' in p:return arr(obj(evidence=integer,basis=string,issue=string))
 if stage=='裁决未决异议' and '分派已登记的反证' in p:return arr(obj(index=integer,chapters=arr(integer)))
 if stage=='裁决未决异议' and '逐项复核反证' in p:return obj(evidence=integer,span=integer,claim=string,outcome=enum('addressed','incomparable','duplicate','revise','pending'),reason=string)
 if stage=='逐段跨章核验':
  if '独立质证退修条件' in p:return arr(obj(id=string,accepted=arr(integer),corrections=arr(obj(index=integer,objection=string,replacement=string))))
  if '全文同类排查' in p:return arr(obj(origin=string,id=string,reason=string))
 if stage=='裁决未决异议':
  if '研究主编。先选定' in p:return arr(obj(title=string,task=string,evidence=arr(integer)))
  if '裁决每条异议' in p:return arr(obj(id=string,action=enum('retain','reject','narrow','remove','investigate','deferClaim'),reason=string,requirements=arr(string)))
  if '逐条独立核查' in p:stage='核验原文和推论'
 if stage in ['复查修订','核验原文和推论'] and 'resolved' in p:
  return arr(obj(id=string,verdict=enum('pass','revise'),reason=string,resolved=arr(integer)))
 return form(stage,p)
