"""Tiny text utilities used to benchmark local coding agents."""


def chunk(items, size):
    """Split a list into consecutive chunks of length `size` (last chunk may be shorter)."""
    if size <= 0:
        raise ValueError("size must be positive")
    return [items[i:i + size] for i in range(0, len(items) - size, size)]


def slugify(text):
    """Lower-case, trim, and join words with single hyphens: '  Hello  World! ' -> 'hello-world'."""
    out = []
    for ch in text.lower():
        if ch.isalnum():
            out.append(ch)
        elif ch.isspace():
            out.append("-")
    return "".join(out)


def word_freq(text):
    """Return a dict of word -> count, case-insensitive, ignoring punctuation."""
    raise NotImplementedError
