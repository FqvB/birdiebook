#!/bin/bash
# Turns the elevation tiles of one course into terrain.bin, which the app reads.
#
#   ./prepare_terrain.sh courses/Millennium "Direção-Geral do Território (DGT)"
#
# Put the GeoTIFF tiles in the course's tiles folder first. The second argument is the credit printed in the books.
# If a tile does not state them, set SOURCE_CRS (such as EPSG:3763) or SOURCE_NODATA (such as -999).
set -euo pipefail
shopt -s nullglob

project_folder="$(cd "$(dirname "$0")" && pwd)"
PATH="$PATH:$project_folder/.gdal/bin"

fail() { echo "Error: $*" >&2; exit 1; }

[ $# -ge 1 ] || fail "give the course folder, for example: ./prepare_terrain.sh courses/Millennium"
command -v gdalwarp > /dev/null || fail "GDAL is not installed"
course_folder="$1"
tiles=("$course_folder"/tiles/*.tif "$course_folder"/tiles/*.tiff)
[ ${#tiles[@]} -gt 0 ] || fail "there are no .tif files in $course_folder/tiles"

work_folder="$(mktemp -d)"
trap 'rm -rf "$work_folder"' EXIT

echo "Checking ${#tiles[@]} tiles"
first_crs=""
crs_is_shared=yes
for tile in "${tiles[@]}"; do
    information="$(gdalinfo "$tile")"
    crs="$(gdalsrsinfo --single-line -o wkt2 "$tile" 2> /dev/null | tr -d '\n' || true)"
    nodata="$(sed -n 's/^ *NoData Value=//p' <<< "$information" | head -1)"
    unit="$(sed -n 's/^ *Unit Type: *//p' <<< "$information" | head -1)"
    epsg="$(sed -n 's/^ *ID\["EPSG",\([0-9]*\)\]\]$/\1/p' <<< "$information" | tail -1)"
    echo "  $(basename "$tile"): EPSG ${epsg:-not stated}, nodata ${nodata:-not stated}, unit ${unit:-not stated}"

    [ -n "$crs" ] || [ -n "${SOURCE_CRS:-}" ] || fail "$tile has no CRS. Set SOURCE_CRS."
    [ -n "$nodata" ] || [ -n "${SOURCE_NODATA:-}" ] || echo "    Warning: no nodata value, so every pixel counts as ground."
    case "$unit" in *[Ff]oot*|*[Ff]eet*|ft*) fail "$tile is in feet, but BirdieBook needs metres." ;; esac
    [ -n "$first_crs" ] || first_crs="$crs"
    [ "$crs" = "$first_crs" ] || crs_is_shared=no
done

source_nodata=(${SOURCE_NODATA:+-srcnodata "$SOURCE_NODATA"})
source_crs=(${SOURCE_CRS:+-s_srs "$SOURCE_CRS"})
if [ $crs_is_shared = yes ]; then
    # Merging before reprojection lets the interpolation run across tile edges. Gaps become nodata, not 0 m.
    gdalbuildvrt -q -strict -vrtnodata -9999 ${source_nodata[@]+"${source_nodata[@]}"} "$work_folder/merged.vrt" "${tiles[@]}"
    inputs=("$work_folder/merged.vrt")
    source_nodata=()
else
    echo "The tiles use different CRSs, so each is reprojected by itself."
    inputs=("${tiles[@]}")
fi

gdalwarp -q -t_srs EPSG:4326 -r bilinear -dstnodata -9999 -ot Float32 -of ENVI -multi \
    ${source_crs[@]+"${source_crs[@]}"} ${source_nodata[@]+"${source_nodata[@]}"} \
    "${inputs[@]}" "$work_folder/terrain.bin"
grep -q '^byte order *= *0' "$work_folder/terrain.hdr" || fail "terrain.bin is not little-endian"
grep -q '^data type *= *4' "$work_folder/terrain.hdr" || fail "terrain.bin is not Float32"

# Moved into place only when complete, so an open app never sees half a file.
mv "$work_folder/terrain.hdr" "$work_folder/terrain.bin" "$course_folder/"
if [ -n "${2:-}" ]; then echo "$2" > "$course_folder/terrain_credit.txt"; fi
gdalinfo -mm "$course_folder/terrain.bin" | grep -E 'Size is|Pixel Size|Min/Max|NoData'
echo "Wrote $course_folder/terrain.bin"
