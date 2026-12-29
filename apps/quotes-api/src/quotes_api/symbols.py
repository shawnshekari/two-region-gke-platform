"""The ticker symbols that quotes-api knows.

The list is short and fixed, because the prices are synthetic. A request for any other symbol
is refused and counted, since a sudden rise usually means that a caller has a fault.
"""

KNOWN_SYMBOLS: dict[str, str] = {
    "AAPL": "Apple",
    "AMD": "Advanced Micro Devices",
    "AMZN": "Amazon",
    "BAC": "Bank of America",
    "BLK": "BlackRock",
    "C": "Citigroup",
    "CSCO": "Cisco Systems",
    "DIS": "Walt Disney",
    "GOOG": "Alphabet",
    "GS": "Goldman Sachs",
    "IBM": "IBM",
    "INTC": "Intel",
    "JPM": "JPMorgan Chase",
    "KO": "Coca-Cola",
    "MA": "Mastercard",
    "META": "Meta Platforms",
    "MS": "Morgan Stanley",
    "MSFT": "Microsoft",
    "NFLX": "Netflix",
    "NVDA": "NVIDIA",
    "ORCL": "Oracle",
    "PEP": "PepsiCo",
    "SCHW": "Charles Schwab",
    "TSLA": "Tesla",
    "V": "Visa",
    "WFC": "Wells Fargo",
    "WMT": "Walmart",
}
