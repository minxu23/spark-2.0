"""Figures derived from research records: valuations, results against expectations, and plan against actual.

Mirrors InvestmentAnalysis in SparkCore. contracts/schemas/investment/calculations.json and scenarios.json hold the
samples that both must pass. Money and rates are decimals. Only the search for an internal
rate of return uses binary floating point, and its answer is rounded to 0.0001%.
"""
from decimal import ROUND_HALF_EVEN, Decimal, localcontext

# Stored with every result. Raise it when a formula changes, so that older results are shown as such.
FORMULA = 1
PLACES = Decimal("0.000001")
LARGEST = Decimal(10) ** 24
PERCENT = Decimal(100)
# Division leaves a remainder far below this.
NOTHING = Decimal("1e-9")
MAX_PERIOD = 30
# A rate of return is looked for between -90% and 1000%.
LOW, HIGH = 1 / 11, 10.0


def flow_number(key):
    """The period of a cash flow key such as `flow-3`, or None."""
    number = key.removeprefix("flow-")
    if number == key or not number.isascii() or not number.isdigit() or str(int(number)) != number or int(number) > MAX_PERIOD:
        return None
    return int(number)


def text(value):
    """At most six decimals, without trailing zeros."""
    shown = format(value.quantize(PLACES, rounding=ROUND_HALF_EVEN), "f")
    shown = shown.rstrip("0").rstrip(".")
    return "0" if shown in ("-0", "") else shown


# Valuations

def compute(data, figure):
    """`figure` returns (value, reason) for a recorded figure. Missing input is named, never counted as zero."""
    with localcontext() as context:
        context.prec = 38
        base, problems = resolve(data["inputs"], figure)
        cases = [("基准", base, problems)]
        for scenario in data.get("scenarios", []):
            changed, more = resolve(scenario["changes"], figure)
            keys = {item["key"] for item in scenario["changes"]}
            cases.append((scenario["name"], {**{k: v for k, v in base.items() if k not in keys}, **changed},
                          {**{k: v for k, v in problems.items() if k not in keys}, **more}))
        result = dict(formula=FORMULA, cases=[dict(name=name, **evaluate(data, values, reasons)) for name, values, reasons in cases])
        measure = main_value(data["method"], result["cases"][0])
        if measure:
            result["measure"] = measure
        if "sensitivity" in data and measure:
            table = data["sensitivity"]
            result["grid"] = [[evaluate(data, {**base, table["row"]: Decimal(row), table["column"]: Decimal(column)},
                                        {k: v for k, v in problems.items() if k not in (table["row"], table["column"])})["values"].get(measure, "")
                               for column in table["columns"]] for row in table["rows"]]
        return result


def resolve(inputs, figure):
    values, problems = {}, {}
    for item in inputs:
        if "value" in item:
            values[item["key"]] = Decimal(item["value"])
        elif "observation" in item:
            value, reason = figure(item["observation"])
            if reason:
                problems[item["key"]] = reason
            else:
                values[item["key"]] = value
    return values, problems


def main_value(method, case):
    order = {"cashflow": ("npv",), "dcf": ("perShare", "equity", "enterprise")}.get(method, ())
    return next((key for key in order if key in case["values"]), "")


def evaluate(data, values, reasons):
    found, problems = {}, []

    def take(key):
        if key in values:
            return values[key]
        problems.append(reasons.get(key, "missing") + ":" + key)
        return None

    {"cashflow": cashflow, "dcf": discounted, "multiple": compared}[data["method"]](data, values, take, found, problems)
    shown = {}
    for key, value in found.items():
        if isinstance(value, Decimal):
            if abs(value) >= LARGEST:
                problems.append("too_large:" + key)
                continue
            value = text(value)
        shown[key] = value
    return dict(values=shown, problems=problems)


def periods(data, first, values, take):
    """Every period up to the last one that is named anywhere, so that a gap is noticed."""
    named = [flow_number(item["key"]) for group in [data["inputs"], *(s["changes"] for s in data.get("scenarios", []))] for item in group]
    last = max([number for number in named if number is not None], default=first)
    flows = [take(f"flow-{number}") for number in range(first, last + 1)]
    if None in flows:
        return None
    scale = values.get("scale", PERCENT) / PERCENT
    return [flow if number == 0 else flow * scale for number, flow in enumerate(flows, first)]


def factors(rate, count):
    result, factor = [], Decimal(1)
    for _ in range(count + 1):
        result.append(factor)
        factor /= 1 + rate / PERCENT
    return result


def cashflow(data, values, take, found, problems):
    flows = periods(data, 0, values, take)
    rate = take("rate")
    if flows is None:
        return
    if rate is not None:
        discounted_flows = [flow * factor for flow, factor in zip(flows, factors(rate, len(flows) - 1))]
        found["npv"] = sum(discounted_flows, Decimal(0))
    changes = sign_changes(flows)
    rates = returns(flows) if changes else []
    if not changes:
        problems.append("irr_none")
    elif not rates:
        problems.append("irr_range")
    else:
        found["irr"] = rates
        if len(rates) > 1:
            problems.append("irr_multiple")
    for key, series in [("payback", flows)] + ([("discountedPayback", discounted_flows)] if rate is not None else []):
        value = payback(series)
        if value is None:
            problems.append("not_recovered:" + key)
        else:
            found[key] = value


def sign_changes(flows):
    signs = [flow > 0 for flow in flows if flow != 0]
    return sum(a != b for a, b in zip(signs, signs[1:]))


def payback(flows):
    """When the total turns non-negative for good. A cash flow is spread evenly over its period."""
    total, result = Decimal(0), None
    for number, flow in enumerate(flows):
        before, total = total, total + flow
        if total < -NOTHING:
            result = None
        elif result is None:
            result = Decimal(0) if number == 0 or flow == 0 else number - 1 + -before / flow
    return result


def returns(flows):
    """Every rate that makes the net present value zero, lowest first, in percent."""
    values = [float(format(flow, "f")) for flow in flows]
    size = max(abs(value) for value in values)
    found = [(1 / x - 1) * 100 for x in roots([value / size for value in values])]
    shown = []
    for rate in sorted(found):
        label = text(Decimal(f"{rate:.4f}"))
        if label not in shown:
            shown.append(label)
    return shown


def roots(terms):
    """Zeros of a polynomial between LOW and HIGH. They lie between the turning points, which are found the same way."""
    while terms and terms[-1] == 0:
        terms = terms[:-1]
    if len(terms) < 2:
        return []
    turns = roots([index * term for index, term in enumerate(terms)][1:])
    points, found = [LOW, *turns, HIGH], []

    def value(x):
        total, size = 0.0, 0.0
        for term in reversed(terms):
            total, size = total * x + term, size * x + abs(term)
        # Rounding leaves a remainder where the curve only touches zero.
        return 0.0 if abs(total) <= size * 1e-13 else total

    for left, right in zip(points, points[1:]):
        a, b = value(left), value(right)
        if a == 0:
            found.append(left)
        if a * b < 0:
            low, high = left, right
            for _ in range(80):
                middle = (low + high) / 2
                if value(middle) * a > 0:
                    low = middle
                else:
                    high = middle
            found.append((low + high) / 2)
    if value(HIGH) == 0:
        found.append(HIGH)
    return found


def discounted(data, values, take, found, problems):
    flows = periods(data, 1, values, take)
    rate = take("rate")
    terminal, base, multiple, growth = data.get("terminal"), None, None, None
    if terminal == "growth":
        growth = take("growth")
    elif terminal == "multiple":
        base, multiple = take("base"), take("multiple")
    if flows is None or rate is None or terminal == "growth" and growth is None or terminal == "multiple" and None in (base, multiple):
        return
    steps = factors(rate, len(flows))
    if terminal == "growth" and growth >= rate:
        problems.append("growth_too_high")
        return
    if terminal and (base if terminal == "multiple" else flows[-1]) <= 0:
        problems.append("terminal_not_positive")
        return
    end = (flows[-1] * (1 + growth / PERCENT) / ((rate - growth) / PERCENT) if terminal == "growth"
           else base * multiple if terminal == "multiple" else Decimal(0))
    found["flows"] = sum((flow * factor for flow, factor in zip(flows, steps[1:])), Decimal(0))
    found["terminal"] = end * steps[-1]
    found["enterprise"] = found["flows"] + found["terminal"]
    if terminal and found["enterprise"] > 0:
        found["terminalShare"] = found["terminal"] / found["enterprise"] * PERCENT
    ownership(values, take, found, problems, {"": found["enterprise"]}, True)


def ownership(values, take, found, problems, totals, enterprise):
    """From the value of the business to that of its owners, and to one share when their number is given."""
    if enterprise:
        debt = take("debt")
        if debt is None:
            return
        totals = {key: total - debt for key, total in totals.items()}
    shares = values.get("shares")
    for key, total in totals.items():
        found["equity" + key] = total
        if shares is not None and shares > 0:
            found["perShare" + key] = total / shares
    if shares is not None and shares <= 0:
        problems.append("shares_not_positive")
    elif shares is None:
        take("shares")


def compared(data, values, take, found, problems):
    base = take("base")
    if base is None:
        return
    if base <= 0:
        problems.append("base_not_positive")
        return
    multiples = sorted(Decimal(peer["multiple"]) for peer in data["peers"])
    middle = len(multiples) // 2
    median = multiples[middle] if len(multiples) % 2 else (multiples[middle - 1] + multiples[middle]) / 2
    chosen = {"Low": multiples[0], "Median": median, "High": multiples[-1]}
    found.update({"multiple" + key: value for key, value in chosen.items()})
    ownership(values, take, found, problems, {key: base * value for key, value in chosen.items()}, data["basis"] == "enterprise")


# Comparisons. A cell says what is known about one figure: `state` is "value" or why there is none.

def difference(cell, base, percent):
    """The change from `base`. A ratio needs a base that isn't zero, and a percentage is compared in points."""
    if base is None or cell["state"] != "value":
        return None
    with localcontext() as context:
        context.prec = 38
        change = Decimal(cell["value"]) - Decimal(base)
        result = dict(change=text(change))
        ratio = change / abs(Decimal(base)) * PERCENT if not percent and Decimal(base) != 0 else None
        if ratio is not None and abs(ratio) < LARGEST:
            result["ratio"] = text(ratio.quantize(Decimal("0.01"), rounding=ROUND_HALF_EVEN))
        return result


def guided(cell, item):
    if cell["state"] != "value" or "low" not in item and "high" not in item:
        return None
    value = Decimal(cell["value"])
    if "low" in item and value < Decimal(item["low"]):
        return "below"
    return "above" if "high" in item and value > Decimal(item["high"]) else "within"
