import pytest


@pytest.fixture(autouse=True)
def columns_120(monkeypatch):
    """A fixed terminal width, so wrapped output is the same in every shell."""
    monkeypatch.setenv("COLUMNS", "120")
