import Foundation

/// ImageCaptureCore sometimes reports a zero vendor ID on iOS. Only then
/// may the camera's name stand in for the USB vendor.
public enum FujiUSBDeviceMatcher {
    public static func isFujifilmCamera(vendorID: Int, name: String?) -> Bool {
        if vendorID != 0 { return vendorID == PTP.fujifilmVendorID }
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !name.isEmpty else { return false }
        let apple = ["IPHONE", "IPAD", "IPOD", "APPLE"]
        let foreign = ["DSC-", "ILCE-", "ZV-", "SONY", "CANON", "EOS", "NIKON", "Z ", "LUMIX", "LEICA",
                       "RICOH", "GR ", "OM-", "OLYMPUS", "PENTAX", "HASSELBLAD", "GOPRO", "DJI", "INSTA360"]
        guard !apple.contains(where: name.contains), !foreign.contains(where: name.hasPrefix) else { return false }
        if name.contains("FUJIFILM") { return true }
        let bodies = ["X100", "X-T", "X-H", "X-S", "X-E", "X-M", "X-PRO", "X-A", "GFX", "FINEPIX"]
        // A body starts a word. In particular, RX100 is not an X100.
        return name.split(whereSeparator: \.isWhitespace).contains { word in
            bodies.contains(where: word.hasPrefix)
        }
    }
}
