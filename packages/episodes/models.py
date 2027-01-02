"""Ask the model that a member chose, with that member's key. There is no other model to fall back to."""
from http.client import HTTPException, HTTPResponse
import json
import math
import random
import socket
import ssl
import time

from packages.foundation.subscription_fetch import _public, _target
from .captions import Failure

ENDPOINTS = {"openrouter": "https://openrouter.ai/api/v1/chat/completions", "anthropic": "https://api.anthropic.com/v1/messages"}
PROVIDERS = (*ENDPOINTS, "compatible")
MOST = 4 * 1024 * 1024
WAIT = 300
SHORTEST = 60   # seconds that an answer needs at least to be worth sending a request
TRIES = 4
_REASONS = {401: "model_key", 403: "model_key", 402: "model_credit", 400: "model_refused", 404: "model_refused", 413: "model_refused",
            422: "model_refused", 429: "model_limited"}


def address(choice):
    """The full address that is asked. A member's own address must be public, so it cannot reach into the server's network."""
    url = ENDPOINTS.get(choice["provider"]) or choice["base"].rstrip("/") + "/chat/completions"
    _target(url)
    return url


class Unanswered(OSError):
    """The request was sent, so the provider may be working on it and may bill it."""


def _post(url, headers, body, wait=WAIT):
    parts, host = _target(url)
    port = parts.port or 443
    answers = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    if not answers:
        raise OSError("No address")
    for answer in answers:
        _public(answer[4][0])
    head = "".join(f"{name}: {value}\r\n" for name, value in {
        "Host": parts.netloc, "User-Agent": "Spark/1.0", "Content-Type": "application/json", "Accept-Encoding": "identity",
        "Content-Length": len(body), "Connection": "close", **headers}.items())
    family, kind, proto, _, place = answers[0]
    context = ssl.create_default_context()
    # Connect to the address that was checked, and ask for the certificate of the name.
    with socket.socket(family, kind, proto) as raw:
        raw.settimeout(30)
        raw.connect(place)
        with context.wrap_socket(raw, server_hostname=host) as stream:
            stream.settimeout(wait)
            stream.sendall(f"POST {parts.path or '/'} HTTP/1.1\r\n{head}\r\n".encode("ascii") + body)
            try:
                with HTTPResponse(stream) as response:
                    response.begin()
                    content = response.read(MOST + 1)
                    if len(content) > MOST:
                        raise Failure("model_answer")
                    return response.status, response.headers, content
            except (OSError, HTTPException) as problem:
                raise Unanswered(type(problem).__name__) from None


def _text(provider, content):
    try:
        reply = json.loads(content)
        if provider == "anthropic":
            text = "\n".join(block["text"] for block in reply["content"] if block.get("type") == "text")
            whole = reply.get("stop_reason") not in ("max_tokens", "refusal")
        else:
            choice = reply["choices"][0]
            text = choice["message"]["content"]
            whole = choice.get("finish_reason") not in ("length", "content_filter")
    except (ValueError, KeyError, IndexError, TypeError, AttributeError):
        raise Failure("model_answer") from None
    if not whole or not isinstance(text, str) or not text.strip():
        raise Failure("model_answer")
    return text


def _usage(content):
    """Tokens in and out, and the bill in millionths of a dollar where the provider tells it. None without the tokens."""
    try:
        usage = json.loads(content)["usage"]
        found = [usage.get("input_tokens", usage.get("prompt_tokens")), usage.get("output_tokens", usage.get("completion_tokens"))]
        found[0] += sum(usage.get(name) or 0 for name in ("cache_creation_input_tokens", "cache_read_input_tokens"))
        if not all(type(number) is int and number >= 0 for number in found):
            return None
        bill = usage.get("cost")
        if usage.get("is_byok"):
            # Then the cost is only the fee, and the model itself is billed elsewhere.
            upstream = usage["cost_details"]["upstream_inference_cost"]
            bill = bill + upstream if upstream else None
        return *found, math.ceil(bill * 1_000_000) if type(bill) in (int, float) and 0 <= bill < 10_000 else None
    except (ValueError, KeyError, TypeError, AttributeError):
        return None


def complete(choice, prompt, limit, post=None, sleep=time.sleep, wait=WAIT, once=False, end=None, used=None, most=None, spend=None):
    """One answer as text. Waits and asks again when the provider is busy.

    `used` is told how many tokens the provider counted, in and out, and its bill, or None when it does not say.
    `most` is the highest price for a million tokens, in and out. OpenRouter passes over whoever asks for more.

    `spend` is called before every request that goes out, and raises when no more may be sent.

    With `once`, a request that was sent and not answered is not repeated, because it may be billed again.
    After `end`, on the monotonic clock, nobody waits any more, so nothing is sent shortly before it."""
    provider, key = choice["provider"], choice["key"]
    headers = ({"x-api-key": key, "anthropic-version": "2023-06-01"} if provider == "anthropic"
               else {"Authorization": "Bearer " + key})
    room = "max_tokens"
    reason = "model_down"
    for turn in range(TRIES):
        left = wait if end is None else min(wait, end - time.monotonic())
        if end is not None and left < SHORTEST:
            raise Failure(reason if turn else "model_slow")
        pause = 5 * 2 ** turn + random.random()
        asked = {"model": choice["model"], room: limit, "messages": [{"role": "user", "content": prompt}]}
        if most and provider == "openrouter":
            asked["provider"] = {"max_price": {"prompt": most[0], "completion": most[1], "request": 0}}
        body = json.dumps(asked, ensure_ascii=False).encode()
        if spend:
            spend()
        try:
            status, answered, content = (post(address(choice), headers, body) if post else _post(address(choice), headers, body, left))
        except ValueError:
            # Not a public HTTPS address.
            raise Failure("model_refused") from None
        except Unanswered:
            if once:
                raise Failure("model_slow") from None
            reason = "model_down"
        except (OSError, HTTPException):
            reason = "model_down"
        else:
            if status == 200:
                if used:
                    used(_usage(content))
                return _text(provider, content)
            if status == 400 and provider == "compatible" and room == "max_tokens" and b"max_completion_tokens" in content:
                # The newer models of OpenAI know the limit under this name only.
                room = "max_completion_tokens"
                continue
            reason = _REASONS.get(status, "model_down")
            if once and status not in (429, 503, 529):
                # A gateway that gave up may stand before a model that is still writing.
                raise Failure("model_slow" if status in (408, 504, 524) else reason)
            if status != 429 and status < 500:
                raise Failure(reason)
            after = answered.get("Retry-After", "")
            pause = min(120, max(pause, int(after))) if after.isdecimal() else pause
        if turn + 1 < TRIES:
            sleep(pause)
    raise Failure(reason)
