"""Content negotiation for compressed HTTP responses."""


def accepts_gzip(header):
    qualities = {}
    for item in header.split(","):
        encoding, _, parameter = item.strip().lower().partition(";")
        if encoding.strip() in ("gzip", "*"):
            try:
                quality = float(parameter.strip().removeprefix("q=")) if parameter else 1
            except ValueError:
                quality = 0
            qualities[encoding.strip()] = quality
    return 0 < qualities.get("gzip", qualities.get("*", 0)) <= 1
