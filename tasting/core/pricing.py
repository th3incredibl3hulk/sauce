"""Anthropic model pricing table (USD per million tokens)."""
from __future__ import annotations

# Format: model_id -> (input_per_mtoken, output_per_mtoken)
_PRICING: dict[str, tuple[float, float]] = {
    "claude-opus-4-7": (15.0, 75.0),
    "claude-opus-4-5": (15.0, 75.0),
    "claude-sonnet-4-6": (3.0, 15.0),
    "claude-haiku-4-5-20251001": (0.8, 4.0),
}

_DEFAULT_MODEL = "claude-sonnet-4-6"


def get_pricing(model_id: str) -> tuple[float, float]:
    """Return (input_per_mtoken, output_per_mtoken) for a model."""
    return _PRICING.get(model_id, _PRICING[_DEFAULT_MODEL])


def compute_cost(model_id: str, input_tokens: int, output_tokens: int) -> float:
    inp, out = get_pricing(model_id)
    return (input_tokens * inp + output_tokens * out) / 1_000_000
