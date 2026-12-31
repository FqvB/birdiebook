"""Writes Sources/BirdieBook/CoordinateSystemTable.swift from the EPSG data that comes with GDAL.

    .gdal/bin/python3 tools/make_coordinate_systems.py

One line per system: code, name, PROJ definition and the area it is meant for (west, south, east, north).
A line that starts with C is a compound system: code, code of its horizontal part, metres per unit of height.
"""
import base64, os, re, sqlite3, zlib
from osgeo import osr

osr.UseExceptions()
project = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
database = sqlite3.connect(os.path.join(project, ".gdal/share/proj/proj.db"))
PROJECTIONS = {"longlat", "utm", "tmerc", "lcc", "sterea", "stere", "somerc", "omerc", "laea", "aea", "merc", "krovak"}
METHODS = {9603: None, 1031: None, 9606: 1, 1033: 1, 1037: 1, 9607: -1, 1032: -1, 1038: -1}  # sign of the rotations

units = {(a, str(c)): f for a, c, f in database.execute("select auth_name, code, conv_factor from unit_of_measure")}


def shift_to_wgs84(datum_system):
    """The most accurate shift that needs no grid file, as PROJ's seven towgs84 numbers."""
    rows = database.execute("""
        select t.method_code, t.tx, t.ty, t.tz, t.rx, t.ry, t.rz, t.scale_difference,
               t.translation_uom_auth_name, t.translation_uom_code, t.rotation_uom_auth_name, t.rotation_uom_code,
               t.scale_difference_uom_auth_name, t.scale_difference_uom_code
        from helmert_transformation t
        left join usage u on u.object_table_name = 'helmert_transformation' and u.object_code = t.code and u.object_auth_name = t.auth_name
        left join extent e on e.auth_name = u.extent_auth_name and e.code = u.extent_code
        where t.source_crs_auth_name = 'EPSG' and t.source_crs_code = ? and t.target_crs_auth_name = 'EPSG' and t.target_crs_code = '4326'
          and t.deprecated = 0
        order by coalesce(t.accuracy, 99), -(e.north_lat - e.south_lat) * (e.east_lon - e.west_lon)""", (datum_system,))
    for row in rows:
        if int(row[0]) not in METHODS:
            continue
        sign = METHODS[int(row[0])]
        metres = units.get((row[8], str(row[9])), 1)
        numbers = [value * metres for value in row[1:4]]
        if sign is None:
            return numbers + [0, 0, 0, 0]
        seconds = units[(row[10], str(row[11]))] * 180 / 3.141592653589793 * 3600
        return numbers + [sign * value * seconds for value in row[4:7]] + [row[7] * units[(row[12], str(row[13]))] * 1e6]
    return None


def definition(code):
    system = osr.SpatialReference()
    system.ImportFromEPSG(code)
    text = re.sub(r"\+(no_defs|type=crs|wktext)\s*", "", system.ExportToProj4()).strip()
    parts = dict((p[1:].split("=") + [""])[:2] for p in text.split())
    if parts.get("proj") not in PROJECTIONS or "axis" in parts or "pm" in parts or "nadgrids" in parts or "R_A" in parts:
        return None
    if parts["proj"] == "krovak" and "lat_0" not in parts:
        return None
    given = [float(v) for v in parts.pop("towgs84").split(",")] if "towgs84" in parts else None
    for key in ("ellps", "datum", "a", "b", "rf", "R"):
        parts.pop(key, None)
    parts["a"] = repr(system.GetSemiMajor())
    parts["rf"] = repr(system.GetInvFlattening())
    datum = database.execute("select geodetic_crs_code from projected_crs where auth_name='EPSG' and code=?", (str(code),)).fetchone()
    shift = shift_to_wgs84(datum[0] if datum else str(code)) or given
    if shift and any(shift):
        parts["towgs84"] = ",".join("%.10g" % v for v in shift)
    return " ".join(k + ("=" + v if v else "") for k, v in parts.items())


lines, known = [], set()
for code, name, w, s, e, n in database.execute("""
        select c.code, c.name, x.west_lon, x.south_lat, x.east_lon, x.north_lat from crs_view c
        join usage u on u.object_code = c.code and u.object_auth_name = 'EPSG'
             and u.object_table_name = case c.type when 'projected' then 'projected_crs' else 'geodetic_crs' end
        join extent x on x.auth_name = u.extent_auth_name and x.code = u.extent_code
        where c.auth_name = 'EPSG' and c.deprecated = 0 and c.type in ('projected', 'geographic 2D') group by c.code order by cast(c.code as integer)"""):
    try:
        text = definition(int(code))
    except RuntimeError:
        text = None
    code = str(code)
    if text:
        known.add(code)
        lines.append("\t".join([code, name, text] + ["%g" % v for v in (w, s, e, n)]))
print(len(lines), "systems")
for code, horizontal, factor in database.execute("""
        select c.code, c.horiz_crs_code, m.conv_factor from compound_crs c
        join vertical_crs v on v.code = c.vertical_crs_code and v.auth_name = c.vertical_crs_auth_name
        join axis a on a.coordinate_system_code = v.coordinate_system_code and a.coordinate_system_auth_name = v.coordinate_system_auth_name
        join unit_of_measure m on m.code = a.uom_code and m.auth_name = a.uom_auth_name
        where c.auth_name = 'EPSG' and c.horiz_crs_auth_name = 'EPSG' and c.deprecated = 0"""):
    if str(horizontal) in known:
        lines.append("C\t%s\t%s\t%.12g" % (code, horizontal, factor))
raw = zlib.compressobj(9, zlib.DEFLATED, -15)
packed = base64.b64encode(raw.compress("\n".join(lines).encode()) + raw.flush()).decode()
with open(os.path.join(project, "Sources/BirdieBook/CoordinateSystemTable.swift"), "w") as file:
    file.write("// Made by tools/make_coordinate_systems.py from the EPSG Dataset (epsg.org) as distributed with PROJ. Do not edit.\n"
               "/// Deflated text in base64. The script describes its lines.\nlet coordinateSystemTable = \"\"\"\n")
    file.write("\\\n".join(packed[i:i + 4000] for i in range(0, len(packed), 4000)) + "\n\"\"\"\n")
print(len(lines), "lines,", len(packed) // 1024, "KB")
