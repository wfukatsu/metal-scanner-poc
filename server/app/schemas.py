from __future__ import annotations

import base64
from enum import Enum
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

from .config import DISCLAIMER_TEXT


class MaterialClass(str, Enum):
    carbon_steel = "carbon_steel"
    stainless = "stainless"
    aluminum = "aluminum"
    copper = "copper"
    brass = "brass"
    titanium = "titanium"
    non_metal = "non_metal"
    unknown = "unknown"


class ChannelRGBStats(BaseModel):
    mean_r: float = Field(ge=0.0, le=1.0)
    mean_g: float = Field(ge=0.0, le=1.0)
    mean_b: float = Field(ge=0.0, le=1.0)


class ImageROIStats(BaseModel):
    rgb: ChannelRGBStats
    mean_saturation: float = Field(ge=0.0, le=1.0)
    mean_luminance: float = Field(ge=0.0, le=1.0)
    clipped_white_ratio: float = Field(ge=0.0, le=1.0)
    pixel_count: int = Field(gt=0)


class FlashImageDelta(BaseModel):
    luminance_delta: float
    saturation_delta: float
    r_delta: float
    g_delta: float
    b_delta: float
    measurement_note: str


class MagneticFieldReading(BaseModel):
    status: str
    baseline_micro_tesla: float | None = None
    specimen_micro_tesla: float | None = None
    delta_micro_tesla: float | None = None
    note: str | None = None


class FeatureSet(BaseModel):
    ambient: ImageROIStats
    flash: ImageROIStats
    flash_delta: FlashImageDelta
    magnetic_field: MagneticFieldReading


class CaptureConditions(BaseModel):
    exposure_lock: str
    white_balance_lock: str
    focus_lock: str
    flash_supported: bool
    flash_fired: bool
    constraints: list[str] = Field(default_factory=list)


class AnalyzeRequest(BaseModel):
    model_config = ConfigDict(extra="ignore")

    schema_version: str = Field(min_length=1, max_length=32)
    scan_id: str = Field(min_length=1, max_length=128)
    ambient_roi_jpeg_base64: str = Field(min_length=4)
    flash_roi_jpeg_base64: str = Field(min_length=4)
    features: FeatureSet
    capture_conditions: CaptureConditions

    @field_validator("ambient_roi_jpeg_base64", "flash_roi_jpeg_base64")
    @classmethod
    def validate_base64(cls, value: str) -> str:
        try:
            decoded = base64.b64decode(value, validate=True)
        except Exception as exc:  # noqa: BLE001
            raise ValueError("Invalid base64 image payload.") from exc
        if len(decoded) == 0:
            raise ValueError("Image payload must not be empty.")
        return value


class StructuredModelOutput(BaseModel):
    """Strict schema validated on untrusted OpenAI model JSON (NFR-07)."""

    model_config = ConfigDict(extra="forbid")

    predicted_class: MaterialClass
    rationale: str = Field(min_length=1, max_length=1500)
    observed_cues: list[str] = Field(default_factory=list, max_length=10)


class AnalyzeResponse(BaseModel):
    status: Literal["succeeded", "refused"]
    predicted_class: MaterialClass
    rationale: str | None = None
    observed_cues: list[str] = Field(default_factory=list)
    refusal_reason: str | None = None
    model: str
    disclaimer: str = DISCLAIMER_TEXT
