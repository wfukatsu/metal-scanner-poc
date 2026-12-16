#!/usr/bin/env python3
"""Generate an updatable Core ML NeuralNetworkClassifier (.mlmodel) for Metal Scanner PoC.

Zero third-party dependencies: encodes Core ML Specification v4 protobuf wire format
directly and can be validated immediately with `xcrun coremlcompiler compile`.

Architecture:
- Input: `features` Float32[1552]
    * 768 dims: Vision VNGenerateImageFeaturePrintRequest (Rev 2, NPU) for ambient ROI
    * 768 dims: Vision VNGenerateImageFeaturePrintRequest (Rev 2, NPU) for flash ROI
    *  16 dims: Deterministic optical & magnetic features (RGB, saturation, luminance,
                clipped white ratio, flash deltas, magnetic availability/delta)
- Layer 1: InnerProduct (1552 -> 64, bias, isUpdatable=True)
- Layer 2: ReLU
- Layer 3: InnerProduct (64 -> 7, bias, isUpdatable=True)
- Layer 4: Softmax -> `classProbability`
- Outputs: `materialClass` (String), `classProbability` (Dictionary<String, Double>)
- Updatable via `MLUpdateTask` (CategoricalCrossEntropyLoss + AdamOptimizer)
"""

from __future__ import annotations

import argparse
import math
import random
import struct
from pathlib import Path
from typing import Iterable, Sequence

INPUT_DIM = 768 + 768 + 32  # 1568 (v2: 768 ambient + 768 flash + 32 radiometric/Lab/BRDF/magnetic)
HIDDEN_DIM = 64
CLASS_LABELS: tuple[str, ...] = (
    "carbon_steel",
    "stainless",
    "aluminum",
    "copper",
    "brass",
    "titanium",
    "non_metal",
)

# Core ML ArrayFeatureType.ArrayDataType.FLOAT32 = 65568
ARRAY_DATA_TYPE_FLOAT32 = 65568


# ---- Minimal Protobuf Wire Format Helpers (proto3) ----

def _encode_varint(value: int) -> bytes:
    if value < 0:
        value &= (1 << 64) - 1
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            break
    return bytes(out)


def _tag(field_number: int, wire_type: int) -> bytes:
    return _encode_varint((field_number << 3) | wire_type)


def _field_varint(field_number: int, value: int) -> bytes:
    return _tag(field_number, 0) + _encode_varint(value)


def _field_bool(field_number: int, value: bool) -> bytes:
    return _field_varint(field_number, 1 if value else 0)


def _field_double(field_number: int, value: float) -> bytes:
    return _tag(field_number, 1) + struct.pack("<d", value)


def _field_bytes(field_number: int, payload: bytes) -> bytes:
    return _tag(field_number, 2) + _encode_varint(len(payload)) + payload


def _field_string(field_number: int, text: str) -> bytes:
    return _field_bytes(field_number, text.encode("utf-8"))


def _field_packed_floats(field_number: int, values: Sequence[float]) -> bytes:
    payload = struct.pack(f"<{len(values)}f", *values)
    return _field_bytes(field_number, payload)


def _field_packed_int64(field_number: int, values: Iterable[int]) -> bytes:
    payload = b"".join(_encode_varint(v) for v in values)
    return _field_bytes(field_number, payload)


# ---- Core ML Protobuf Message Builders ----

def _double_param(default: float, min_val: float, max_val: float) -> bytes:
    double_range = _field_double(1, min_val) + _field_double(2, max_val)
    return _field_double(1, default) + _field_bytes(10, double_range)


def _int64_param(default: int, min_val: int, max_val: int) -> bytes:
    int64_range = _field_varint(1, min_val) + _field_varint(2, max_val)
    return _field_varint(1, default) + _field_bytes(10, int64_range)


def _bool_param(default: bool) -> bytes:
    return _field_bool(1, default)


def _array_feature_desc(name: str, desc: str, shape: Sequence[int]) -> bytes:
    array_type = _field_packed_int64(1, shape) + _field_varint(2, ARRAY_DATA_TYPE_FLOAT32)
    feature_type = _field_bytes(5, array_type)
    return _field_string(1, name) + _field_string(2, desc) + _field_bytes(3, feature_type)


def _string_feature_desc(name: str, desc: str) -> bytes:
    feature_type = _field_bytes(3, b"")  # StringFeatureType {}
    return _field_string(1, name) + _field_string(2, desc) + _field_bytes(3, feature_type)


def _string_dict_feature_desc(name: str, desc: str) -> bytes:
    dict_type = _field_bytes(2, b"")  # stringKeyType = StringFeatureType {}
    feature_type = _field_bytes(6, dict_type)
    return _field_string(1, name) + _field_string(2, desc) + _field_bytes(3, feature_type)


def _weight_params(values: Sequence[float], updatable: bool = True) -> bytes:
    return _field_packed_floats(1, values) + _field_bool(50, updatable)


def _inner_product_layer(
    name: str,
    input_name: str,
    output_name: str,
    in_channels: int,
    out_channels: int,
    weights: Sequence[float],
    biases: Sequence[float],
    updatable: bool = True,
) -> bytes:
    assert len(weights) == in_channels * out_channels
    assert len(biases) == out_channels
    ip_params = (
        _field_varint(1, in_channels)
        + _field_varint(2, out_channels)
        + _field_bool(10, True)  # hasBias
        + _field_bytes(20, _weight_params(weights))
        + _field_bytes(21, _weight_params(biases))
    )
    return (
        _field_string(1, name)
        + _field_string(2, input_name)
        + _field_string(3, output_name)
        + _field_bool(10, updatable)
        + _field_bytes(140, ip_params)
    )


def _relu_layer(name: str, input_name: str, output_name: str) -> bytes:
    activation_params = _field_bytes(10, b"")  # ActivationReLU {}
    return (
        _field_string(1, name)
        + _field_string(2, input_name)
        + _field_string(3, output_name)
        + _field_bytes(130, activation_params)
    )


def _softmax_layer(name: str, input_name: str, output_name: str) -> bytes:
    return (
        _field_string(1, name)
        + _field_string(2, input_name)
        + _field_string(3, output_name)
        + _field_bytes(175, b"")  # SoftmaxLayerParams {}
    )


def build_updatable_metal_classifier_mlmodel(seed: int = 20261216, input_dim: int = INPUT_DIM) -> bytes:
    rng = random.Random(seed)

    # Deterministic small Xavier/He initialization
    w1_scale = math.sqrt(2.0 / input_dim) * 0.5
    w1 = [rng.gauss(0.0, w1_scale) for _ in range(input_dim * HIDDEN_DIM)]
    b1 = [0.0] * HIDDEN_DIM

    w2_scale = math.sqrt(1.0 / HIDDEN_DIM) * 0.5
    w2 = [rng.gauss(0.0, w2_scale) for _ in range(HIDDEN_DIM * len(CLASS_LABELS))]
    b2 = [0.0] * len(CLASS_LABELS)

    layers = [
        _inner_product_layer(
            name="hidden_dense",
            input_name="features",
            output_name="hidden_pre",
            in_channels=input_dim,
            out_channels=HIDDEN_DIM,
            weights=w1,
            biases=b1,
            updatable=True,
        ),
        _relu_layer(
            name="hidden_relu",
            input_name="hidden_pre",
            output_name="hidden_out",
        ),
        _inner_product_layer(
            name="classifier_dense",
            input_name="hidden_out",
            output_name="logits",
            in_channels=HIDDEN_DIM,
            out_channels=len(CLASS_LABELS),
            weights=w2,
            biases=b2,
            updatable=True,
        ),
        _softmax_layer(
            name="classifier_softmax",
            input_name="logits",
            output_name="classProbability",
        ),
    ]

    # Update parameters: CategoricalCrossEntropyLoss + AdamOptimizer
    cce = _field_string(1, "classProbability") + _field_string(2, "classProbability_true")
    loss_layer = _field_string(1, "cross_entropy_loss") + _field_bytes(10, cce)

    adam = (
        _field_bytes(1, _double_param(0.005, 0.0001, 0.1))   # learningRate
        + _field_bytes(2, _int64_param(4, 1, 64))            # miniBatchSize
        + _field_bytes(3, _double_param(0.9, 0.5, 0.999))    # beta1
        + _field_bytes(4, _double_param(0.999, 0.8, 0.9999)) # beta2
        + _field_bytes(5, _double_param(1e-8, 1e-10, 1e-4))  # eps
    )
    optimizer = _field_bytes(11, adam)

    update_params = (
        _field_bytes(1, loss_layer)
        + _field_bytes(2, optimizer)
        + _field_bytes(3, _int64_param(25, 1, 200))  # epochs
        + _field_bytes(10, _bool_param(True))        # shuffle
        + _field_bytes(20, _int64_param(42, 0, 2**31 - 1))  # seed
    )

    string_class_labels = b"".join(_field_string(1, label) for label in CLASS_LABELS)

    nn_classifier = (
        b"".join(_field_bytes(1, layer) for layer in layers)
        + _field_bytes(10, update_params)
        + _field_bytes(100, string_class_labels)
        + _field_string(200, "classProbability")  # labelProbabilityLayerName
    )

    metadata = (
        _field_string(
            1,
            "On-device updatable neural network classifier v2 for Metal Scanner PoC "
            "(Vision FeaturePrint Rev2 ambient+flash + RAW/Lab/BRDF/magnetic features).",
        )
        + _field_string(2, "2.0.0")
        + _field_string(3, "metal-scanner-poc")
    )

    description = (
        _field_bytes(
            1,
            _array_feature_desc(
                "features",
                f"{input_dim}-dim multimodal feature vector (768 ambient + 768 flash + {input_dim - 1536} optical/RAW/Lab/BRDF/magnetic).",
                [input_dim],
            ),
        )
        + _field_bytes(
            10,
            _string_feature_desc("materialClass", "Predicted metal/material class ID."),
        )
        + _field_bytes(
            10,
            _string_dict_feature_desc(
                "classProbability",
                "Uncalibrated per-class model scores (not calibrated probabilities).",
            ),
        )
        + _field_string(11, "materialClass")
        + _field_string(12, "classProbability")
        + _field_bytes(
            50,
            _array_feature_desc(
                "features",
                f"{input_dim}-dim training feature vector.",
                [input_dim],
            ),
        )
        + _field_bytes(
            50,
            _string_feature_desc(
                "materialClass",
                "Ground-truth class label ID for on-device MLUpdateTask training.",
            ),
        )
        + _field_bytes(100, metadata)
    )

    model = (
        _field_varint(1, 4)  # specificationVersion = 4 (supports updatable NN)
        + _field_bytes(2, description)
        + _field_bool(10, True)  # isUpdatable = true
        + _field_bytes(403, nn_classifier)
    )
    return model


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("ios/MetalScannerApp/Resources/MetalMaterialClassifier.mlmodel"),
        help="Destination path for the generated .mlmodel file.",
    )
    parser.add_argument(
        "--input-dim",
        type=int,
        default=INPUT_DIM,
        help="Feature vector input dimension (default: 1568 for v2 RAW/Lab/BRDF).",
    )
    args = parser.parse_args()
    data = build_updatable_metal_classifier_mlmodel(input_dim=args.input_dim)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(data)
    print(f"Generated {args.output} ({len(data):,} bytes, input_dim={args.input_dim}, classes={len(CLASS_LABELS)})")


if __name__ == "__main__":
    main()
