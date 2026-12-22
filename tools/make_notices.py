#!/usr/bin/env python3
"""Writes THIRD_PARTY_NOTICES.md from the vendored license files and, for code that carries its
license only in a source header, from that header (exact texts), plus the model credits. Run
after updating anything in third_party/: python3 -I tools/make_notices.py"""
import pathlib
import re
import textwrap

root = pathlib.Path(__file__).resolve().parent.parent
tp = root / "third_party"

cmlx = "mlx-swift/Source/Cmlx"
grammar = "mlx-swift-lm/Libraries/MLXCXGrammar/xgrammar"

code = [  # (name, use, license, license file or header, notice file)
    ("mlx-swift 0.32.3", "GPU array framework (dialogue model)", "MIT", "mlx-swift/LICENSE", None),
    ("MLX (C++)", "inside mlx-swift", "MIT", "mlx-swift/Source/Cmlx/mlx/LICENSE", None),
    ("mlx-c", "inside mlx-swift", "MIT", "mlx-swift/Source/Cmlx/mlx-c/LICENSE", None),
    ("{fmt}", "inside mlx-swift", "MIT", "mlx-swift/Source/Cmlx/fmt/LICENSE", None),
    ("JSON for Modern C++", "inside mlx-swift", "MIT", "mlx-swift/Source/Cmlx/json/LICENSE.MIT", None),
    ("metal-cpp", "inside mlx-swift", "Apache-2.0", "mlx-swift/Source/Cmlx/metal-cpp/LICENSE.txt", None),
    ("PocketFFT", "FFTs, inside MLX", "BSD-3-Clause", f"{cmlx}/mlx/mlx/3rdparty/pocketfft.h", None),
    ("V8 small vector", "`small_vector.h`, inside MLX (modified by Apple)", "BSD-3-Clause", f"{cmlx}/mlx/mlx/small_vector.h", None),
    ("ThreadPool", "`threadpool.h`, inside MLX (modified by Apple)", "zlib", f"{cmlx}/mlx/mlx/threadpool.h", None),
    ("expm1f", "Metal kernel function by Norbert Juffa, inside MLX", "BSD-2-Clause", f"{cmlx}/mlx-generated/metal/expm1f.h", None),
    ("Thrust complex exponential", "`cexpf.h`, a Metal kernel function forked from NVIDIA CCCL, inside MLX (modified by Apple)",
     "Apache-2.0", f"{cmlx}/mlx-generated/metal/cexpf.h", None),
    ("mlx-swift-lm 3.32.3", "language model loading and guided generation (patched)", "MIT", "mlx-swift-lm/LICENSE", None),
    ("XGrammar", "grammar-constrained decoding, inside mlx-swift-lm (patched shim)", "Apache-2.0",
     "mlx-swift-lm/Libraries/MLXCXGrammar/xgrammar/LICENSE", "mlx-swift-lm/Libraries/MLXCXGrammar/xgrammar/NOTICE"),
    ("picojson", "JSON parser, inside XGrammar", "BSD-2-Clause", f"{grammar}/3rdparty/picojson/picojson.h", None),
    # The vendored header has the copyright line but no license text; upstream (github.com/dmlc/dlpack) is Apache-2.0.
    ("DLPack", "tensor structure header, inside XGrammar", "Apache-2.0", f"{grammar}/3rdparty/dlpack/include/dlpack/dlpack.h", None),
    ("swift-numerics 1.1.1", "dependency of mlx-swift", "Apache-2.0 with Runtime Library Exception", "swift-numerics/LICENSE.txt", None),
]

# Copyright holders stated in the sources rather than the license file.
extra = {
    "swift-numerics 1.1.1": ["Copyright (c) 2019-2025 Apple Inc. and the Swift Numerics project authors"],
}

# Compiled code whose source comments credit an origin by link, without a license text of its own.
credits = [  # (what, link, vendored file)
    ("CPU `exp`, after fastermath and the Cephes library", "https://github.com/akohlmey/fastermath/blob/master/src/exp.c", f"{cmlx}/mlx/mlx/backend/cpu/simd/math.h"),
    ("CPU `sin`/`cos`, from simd_utils and the Cephes library", "https://github.com/JishinMaster/simd_utils/blob/3c1433a86fb38edcc9b02039f3c9a65b16640976/neon_mathfun.h#L357", f"{cmlx}/mlx/mlx/backend/cpu/simd/math.h"),
    ("CPU `erf`, after PyTorch", "https://github.com/pytorch/pytorch/blob/abf28982a8cb43342e7669d859de9543fd804cc9/aten/src/ATen/cpu/vec/vec256/vec256_float.h#L175", f"{cmlx}/mlx/mlx/backend/cpu/simd/math.h"),
    ("Metal `erf`, based on a Stack Overflow answer", "https://stackoverflow.com/questions/35148198/efficient-faithfully-rounded-implementation-of-error-function-erff#answer-35148199", f"{cmlx}/mlx-generated/metal/erf.h"),
    ("Metal 8-bit float conversion, from PyTorch", "https://github.com/pytorch/pytorch/blob/e3643e1e0e923f0fc063dfab6f45c956d568919d/c10/util/Float8_e4m3fn.h#L148", f"{cmlx}/mlx-generated/metal/fp8.h"),
    ("Metal merge sort, based on NVIDIA CUB's algorithm", "https://github.com/NVIDIA/cccl/tree/main/cub/cub", f"{cmlx}/mlx-generated/metal/sort.h"),
    ("NumPy file reading, adapted from supervised-lda", "https://github.com/angeloskath/supervised-lda/blob/master/include/ldaplusplus/NumpyFormat.hpp", f"{cmlx}/mlx/mlx/io/load.cpp"),
    ("`einsum`, based on NumPy", "https://github.com/numpy/numpy/blob/1d49c7f7ff527c696fc26ab2278ad51632a66660/numpy/_core/einsumfunc.py#L743", f"{cmlx}/mlx/mlx/einsum.cpp"),
    ("`einsum`, by way of NumPy, based on opt_einsum", "https://github.com/dgasmith/opt_einsum", f"{cmlx}/mlx/mlx/einsum.cpp"),
    ("Threefry random numbers, based on JAX", "https://github.com/google/jax/blob/main/docs/jep/263-prng.md", f"{cmlx}/mlx/mlx/backend/cpu/threefry.h"),
    ("Hadamard matrices", "http://neilsloane.com/hadamard/", f"{cmlx}/mlx/mlx/backend/common/hadamard.h"),
]


def license_text(path):
    """A license file's text, or for a source file the first comment that holds its license."""
    text = (tp / path).read_text()
    if not path.endswith(".h"): return text.strip()
    comments = [c for c in re.findall(r"/\*[\s\S]*?\*/|(?:^//.*\n)+", text, re.M) if "Copyright" in c]
    terms = [c for c in comments if re.search(r"Redistribution and use|Permission is granted|Licensed under", c)]
    lines = (terms or comments)[0].strip().splitlines()
    if lines[0].startswith("//"):
        lines = [l[2:] for l in lines]
    else:
        lines = [re.sub(r"^/\*+!?", "", lines[0]), *lines[1:]]
        lines[-1] = re.sub(r"\s*\*+/$", "", lines[-1])
        if all(l.startswith(" *") for l in lines[1:] if l.strip()): lines = [l[2:] for l in lines]
    return textwrap.dedent("\n".join(l.rstrip() for l in lines)).strip()

out = ["# Third-party notices",
       "",
       "NPCVoice is licensed under the Apache License 2.0 (see `LICENSE` and `NOTICE`). It includes or",
       "downloads the components below. Generated by `tools/make_notices.py`; don't edit by hand.",
       "",
       "## Models (downloaded by `tools/fetch_models.sh`, bundled in release builds)",
       "",
       "| Model | License | Notes |",
       "|---|---|---|",
       "| [Qwen3.5-2B](https://huggingface.co/Qwen/Qwen3.5-2B), 4-bit MLX conversion by [mlx-community](https://huggingface.co/mlx-community/Qwen3.5-2B-4bit) | Apache-2.0 | By the Qwen team (Alibaba Cloud) |",
       "| [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) v1.0 | Apache-2.0 | By hexgrad. Converted to Core ML (fp32) by `tools/convert_kokoro_coreml.py`, whose graph rewrites preserve its output |",
       "| [misaki](https://github.com/hexgrad/misaki) 0.9.4 English lexicons and Japanese tables | Apache-2.0 | By hexgrad. NPCVoice's English and Japanese G2P are Swift ports of misaki |",
       "| [cutlet](https://github.com/polm/cutlet) | MIT | misaki's `cutlet.py` (romanization rules and kana table), which NPCVoice's Japanese G2P ports, is adapted from cutlet by Paul O'Leary McCann |",
       "",
       "**Voice credits (CC BY).** The Japanese voices `jf_tebukuro` and `jm_kumo` were trained on",
       "readings from the [Koniwa](https://github.com/koniwa/koniwa) project, licensed",
       "[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/): \"tebukurowokaini\" and \"kumonoito\"",
       "(`tnc` readings). Kokoro v1.0's training data also included Koniwa (CC BY 3.0) and",
       "[SIWIS](https://datashare.ed.ac.uk/handle/10283/2353) (CC BY 4.0) audio. Games that ship",
       "these voices should carry this credit.",
       "",
       "## Code",
       ""]
for name, use, lic, path, notice in code:
    out += [f"### {name}", "", f"{use[0].upper() + use[1:]}. License: {lic}.", ""]
    text = license_text(path)
    if lic.startswith("Apache"):
        out += ["The Apache License 2.0 text is in `LICENSE`."]
        holders = [l.strip() for l in text.splitlines() if re.match(r"\s*(Copyright\s*(\(c\)|©|\d)|Copyright \d)", l)]
        holders += extra.get(name, [])
        if holders: out += ["", *[f"> {l}" for l in holders[:3]]]
        if "Runtime Library Exception" in text:
            tail = text[text.index("## Runtime Library Exception"):] if "## Runtime Library Exception" in text else ""
            if tail: out += ["", "```", tail, "```"]
    else:
        out += ["```", text, "```"]
    if name == "JSON for Modern C++":   # parts of the single header have their own holders, also under its MIT tag
        header = (tp / cmlx / "json/single_include/nlohmann/json.hpp").read_text()
        holders = dict.fromkeys(re.findall(r"^// SPDX-FileCopyrightText: (.+)$", header, re.M))
        out += ["", "Copyright holders named in its source, all under `SPDX-License-Identifier: MIT`:", "", *[f"- {h}" for h in holders]]
    if notice:
        out += ["", "NOTICE:", "", "```", (tp / notice).read_text().strip(), "```"]
    out.append("")
out += ["### Origins credited in MLX's source", "",
        "MLX's comments credit these origins by link. The vendored files state no separate license for them.", "",
        "| Code | Origin |", "|---|---|"]
for what, link, path in credits:
    if link not in (tp / path).read_text(): raise SystemExit(f"{path} no longer credits {link}; update `credits`")
    out.append(f"| {what} | <{link}> |")
(root / "THIRD_PARTY_NOTICES.md").write_text("\n".join(out) + "\n")
print("wrote THIRD_PARTY_NOTICES.md")
