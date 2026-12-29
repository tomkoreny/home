#!/usr/bin/env python3
"""One Open-Meteo forecast for the calendar and the wallpaper."""

import json
import math
import os
import time
from datetime import date
from http.client import HTTPException
from pathlib import Path
from tempfile import NamedTemporaryFile
from urllib.request import urlopen

FORECAST = (
    "https://api.open-meteo.com/v1/forecast?latitude=50.08&longitude=14.43"
    "&current=weather_code,temperature_2m,wind_speed_10m,wind_direction_10m,snow_depth,cloud_cover"
    "&daily=weather_code,temperature_2m_max,temperature_2m_min&timezone=Europe%2FPrague&forecast_days=14"
)


def number(value: float) -> float:
    # The API can return null for missing observations. Don't turn one into
    # calm weather, or discard a good forecast in favour of a partial one.
    if not isinstance(value, (int, float)) or not math.isfinite(value):
        raise ValueError("Missing weather reading")
    return value


def weather_report(payload: dict, now: int) -> dict:
    current, daily = payload["current"], payload["daily"]
    days = [
        {"date": date.fromisoformat(day).isoformat(), "code": number(code), "max": number(high), "min": number(low)}
        for day, code, high, low in zip(
            daily["time"], daily["weather_code"], daily["temperature_2m_max"], daily["temperature_2m_min"], strict=True
        )
    ]
    if not days:
        raise ValueError("Missing daily forecast")
    return {
        "updatedAt": now,
        "code": number(current["weather_code"]),
        "temperature": number(current["temperature_2m"]),
        "windSpeed": number(current["wind_speed_10m"]),
        "windDirection": number(current["wind_direction_10m"]),
        "snowDepth": number(current["snow_depth"]),
        "cloudCover": number(current["cloud_cover"]),
        "daily": days,
        "error": "",
    }


def refresh(output: Path) -> None:
    try:
        with urlopen(FORECAST, timeout=20) as response:
            report = weather_report(json.load(response), int(time.time() * 1000))
    except (OSError, HTTPException, KeyError, TypeError, ValueError) as error:
        try:
            report = json.loads(output.read_text())
        except (OSError, ValueError):
            report = {}
        report["error"] = f"Could not update the weather: {error}"

    output.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(mode="w", dir=output.parent, delete_on_close=False) as temporary:
        json.dump(report, temporary)
        temporary.close()
        os.replace(temporary.name, output)


if __name__ == "__main__":
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    refresh(cache / "bar-backends" / "weather.json")
