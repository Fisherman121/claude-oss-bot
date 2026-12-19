import pytest
from textkit import chunk, slugify, word_freq


def test_chunk_exact():
    assert chunk([1, 2, 3, 4], 2) == [[1, 2], [3, 4]]


def test_chunk_remainder():
    assert chunk([1, 2, 3, 4, 5], 2) == [[1, 2], [3, 4], [5]]


def test_chunk_bad_size():
    with pytest.raises(ValueError):
        chunk([1], 0)


def test_slugify_spaces():
    assert slugify("  Hello  World! ") == "hello-world"


def test_slugify_simple():
    assert slugify("Python Rocks") == "python-rocks"


def test_word_freq():
    assert word_freq("The cat, the hat. THE end!") == {"the": 3, "cat": 1, "hat": 1, "end": 1}


def test_word_freq_empty():
    assert word_freq("") == {}
