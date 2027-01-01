/// Likely camera-state prerequisites. A refusal alone cannot identify which
/// setting is active. Leave other failures to the caller's normal error path.
public enum SlotDiagnostic {
    public static func refusalHint(_ code: UInt16, response: UInt16) -> String? {
        guard response == PTP.Response.invalidDevicePropValue else { return nil }
        switch code {
        case FujiProp.dynamicRange:
            return "Turn D-Range Priority off. Check ISO and the Auto ISO ceiling. DR200 needs at least 2× base ISO and DR400 needs 4×."
        case FujiProp.highlight, FujiProp.shadow:
            return "Turn D-Range Priority off before adjusting \(FujiProp.label(code))."
        case FujiProp.clarity:
            return "Switch from continuous drive or bracketing to single-shot drive before setting clarity."
        case FujiProp.monoWarmCool, FujiProp.monoMagentaGreen:
            return "Select Acros or Monochrome before adjusting Monochromatic Color. Sepia and color simulations lock it."
        case FujiProp.colorTemperature:
            return "Set white balance to Kelvin before adjusting color temperature."
        default: return nil
        }
    }
}
