"""One way for every function to refuse a wrong parameter."""


def require(condition: bool, explanation: str) -> None:
    """Raise a ValueError that says what was wrong, unless the condition is true.

    An assert is not used, because Python can be told to skip those. Explanations must not
    contain secrets, because they end up in the logs.
    """
    if not explanation:
        raise ValueError("require() needs an explanation")
    if not condition:
        raise ValueError(explanation)
