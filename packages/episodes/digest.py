"""大会总结, 节目总结 and 专题汇总. The service writes the prompts and the page; here the model is only asked."""
import hashlib
import json
import re

from .captions import Failure

# What an answer must at least hold to be worth keeping.
_NEEDED = dict(show=("### 内容总结", "### 长期主线"), topic=("### 主题综述",), overview=('"overview"', '"trends"'),
               views=('"talks"', '"themes"'))


def _good(text, check):
    if not all(mark in text for mark in _NEEDED[check]):
        return False
    if check in ("overview", "views"):
        found = re.search(r"\{.*\}", text, re.S)
        try:
            return isinstance(json.loads(found[0] if found else text), dict)
        except ValueError:
            return False
    return True


def write(prompts, checks, ask, model, limit, saved=None, keep=lambda key, value: None, progress=lambda words: None):
    """One answer for each prompt, asked once more if it is unusable. What was already paid for comes from the saved steps."""
    answers = []
    for number, (prompt, check) in enumerate(zip(prompts, checks, strict=True), 1):
        progress(f"正在写第 {number} / {len(prompts)} 部分")
        key = hashlib.sha256((model + "\n" + prompt).encode()).hexdigest()
        text = (saved or {}).get(key, "")
        for _ in range(2):
            if text and _good(text, check):
                break
            try:
                text = ask(prompt, limit)
            except Failure as problem:
                if problem.reason != "model_answer":
                    raise
                text = ""
        if not (text and _good(text, check)):
            raise Failure("model_answer")
        keep(key, text)
        answers.append(text)
    return dict(answers=answers)
