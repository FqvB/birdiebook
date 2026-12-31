import CoreLocation
import Foundation

/// Where the elevation data of a country can be downloaded, and what it is called there.
struct TerrainSource {
    let website: String
    let product: String
    let url: URL

    private init(_ website: String, _ product: String, _ address: String) {
        (self.website, self.product, url) = (website, product, URL(string: address)!)
    }

    static func all(inCountry code: String) -> [TerrainSource] { byCountry[code] ?? [] }

    /// For countries that are not in the list.
    static let elsewhere = [
        TerrainSource("List of countries", "with links to their data", "https://en.wikipedia.org/wiki/National_lidar_dataset"),
        TerrainSource("OpenTopography", "surveys all over the world", "https://portal.opentopography.org/datasets"),
    ]

    static func countryCode(of place: GeographicPoint) async -> String? {
        let location = CLLocation(latitude: place.latitude, longitude: place.longitude)
        return try? await CLGeocoder().reverseGeocodeLocation(location).first?.isoCountryCode
    }

    private static let byCountry: [String: [TerrainSource]] = [
        "AT": [TerrainSource("BEV", "ALS DTM 1 m", "https://data.bev.gv.at/")],
        "AU": [TerrainSource("ELVIS", "1 metre DEM", "https://elevation.fsdf.org.au/")],
        "CA": [TerrainSource("Open Canada", "HRDEM, terrain model (DTM)", "https://open.canada.ca/data/en/dataset/957782bf-847c-4644-a757-e383c0057995")],
        "CH": [TerrainSource("swisstopo", "swissALTI3D, 0.5 m", "https://www.swisstopo.admin.ch/en/height-model-swissalti3d")],
        "CZ": [TerrainSource("ČÚZK", "DMR 5G", "https://ags.cuzk.cz/geoprohlizec/")],
        "DK": [TerrainSource("Dataforsyningen", "DHM/Terræn, 0.4 m", "https://dataforsyningen.dk/")],
        "EE": [TerrainSource("Geoportal", "DTM 1 m, or LAZ", "https://geoportaal.maaruum.ee/eng/spatial-data/elevation-data-p308.html")],
        "ES": [TerrainSource("CNIG", "MDT, or LiDAR (LAZ)", "https://centrodedescargas.cnig.es/CentroDescargas/")],
        "FI": [TerrainSource("Maanmittauslaitos", "laser scanning data, or elevation model 2 m", "https://asiointi.maanmittauslaitos.fi/karttapaikka/tiedostopalvelu")],
        "FR": [TerrainSource("IGN", "MNT LiDAR HD, 50 cm", "https://cartes.gouv.fr/telechargement/IGNF_MNT-LIDAR-HD")],
        "GB": [TerrainSource("England", "LIDAR Composite DTM, 1 m", "https://environment.data.gov.uk/survey"),
               TerrainSource("Scotland", "DTM", "https://remotesensingdata.gov.scot/data"),
               TerrainSource("Wales", "DTM", "https://datamap.gov.wales/maps/lidar-viewer/")],
        "IE": [TerrainSource("Open Topographic Lidar Data", "DTM", "https://data.gov.ie/dataset/open-topographic-lidar-data")],
        "LV": [TerrainSource("LĢIA", "laser scanning points (LAS)", "https://www.lgia.gov.lv/en/Digit%C4%81lais%20virsmas%20modelis")],
        "NL": [TerrainSource("AHN", "DTM 0.5 m", "https://www.ahn.nl/dataroom")],
        "NO": [TerrainSource("Høydedata", "DTM1", "https://hoydedata.no/LaserInnsyn2/")],
        "NZ": [TerrainSource("LINZ", "LiDAR 1m DEM", "https://data.linz.govt.nz/")],
        "PL": [TerrainSource("Geoportal", "NMT 1 m, or LAZ", "https://mapy.geoportal.gov.pl/")],
        "PT": [TerrainSource("DGT", "MDT 50 cm", "https://cdd.dgterritorio.gov.pt/")],
        "SE": [TerrainSource("Lantmäteriet", "Markhöjdmodell, 1 m", "https://geotorget.lantmateriet.se/")],
        "US": [TerrainSource("USGS National Map", "1 meter DEM, under 3DEP", "https://apps.nationalmap.gov/downloader/")],
    ]
}
