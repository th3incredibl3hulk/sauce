import pytest
from tasting.core.task import TastingTask


def test_frozen():
    t = TastingTask("id1", "instructions", {"db": "x"}, {"key": "val"})
    with pytest.raises((AttributeError, TypeError)):
        t.task_id = "other"


def test_hashable():
    t = TastingTask("id1", "instructions", {}, {})
    assert hash(t) == hash(TastingTask("id1", "other", {}, {}))
