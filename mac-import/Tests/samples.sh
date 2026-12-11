#!/bin/bash
# Fetches real camera files for the tests: the first megabyte (which holds all the
# metadata) of CC0 samples from raw.pixls.us, and one whole file for the HEIF check.
# A file that can't be fetched is simply left out; the tests use what is there.
#   Tests/samples.sh FOLDER      → FOLDER/*.{DNG,CR3,…} and FOLDER-full/R6.CR3
set -uo pipefail
OUT="${1:?usage: samples.sh FOLDER}"
mkdir -p "$OUT" "$OUT-full"
BASE=https://raw.pixls.us/data

# Downloads to a .part name and renames on success, so a failed fetch leaves no half file.
fetch() { # destination, path on raw.pixls.us, extra curl options…
  local dest="$1" path="$2"
  shift 2
  [[ -s "$dest" ]] && return 0
  if curl -fsSL --retry 2 -m 300 "$@" -o "$dest.part" "$BASE/$path"; then
    mv "$dest.part" "$dest"
  else
    echo "  (couldn't fetch $(basename "$dest"))"
  fi
}
head_of() { fetch "$OUT/$1" "$2" -r 0-1048575; }

head_of GR3.DNG   "Ricoh/GR%20III/R0000357.DNG"
head_of GR3x.DNG  "Ricoh/GR%20IIIx/R0001005.DNG"
head_of R6.CR3    "Canon/EOS%20R6/Canon_EOS_R6_CRAW_ISO_100_nocrop_nodual.CR3"
head_of R.CR3     "Canon/EOS%20R/Canon_EOS_R_CRAW_ISO_100.CR3"
head_of 5DSR.CR2  "Canon/EOS%205DS%20R/_DSR2002.CR2"
head_of 1DX.CR2   "Canon/EOS-1D%20X/RAW_CANON_EOS_1DX.CR2"
head_of Z6.NEF    "Nikon/Z%206/DSC_0750.NEF"
head_of A7M3.ARW  "Sony/ILCE-7M3/UNCOMPRESSED_14bit.ARW"
head_of XT3.RAF   "Fujifilm/X-T3/AFXT2720.RAF"
head_of GH5.RW2   "Panasonic/DC-GH5/_T012010.RW2"
head_of EM1.ORF   "Olympus/E-M1MarkII/Olympus_EM1mk2_Standard_20MP.ORF"
head_of K1.PEF    "Pentax/K-1/IMGP8550.PEF"
fetch "$OUT-full/R6.CR3" "Canon/EOS%20R6/Canon_EOS_R6_CRAW_ISO_100_nocrop_nodual.CR3"

ls -l "$OUT" "$OUT-full"
exit 0
