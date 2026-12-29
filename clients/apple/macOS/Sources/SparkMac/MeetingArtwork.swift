// Shared by the Mac and mobile shelves. All editions of a series share its ink and motif.
enum MeetingArtwork {
    static func pattern(_ series: String) -> Int {
        let token = series.split(separator: " ").first.map(String.init) ?? series
        switch token {
        case "OCP": return 6
        case "All-In": return 1
        case "Agentic": return 7
        case "AI": return 3
        default: return series.utf8.reduce(0) { ($0 * 31 + Int($1)) % 9 }
        }
    }

    static let coverPalette: [UInt32] = [0x167BA3, 0xC34E35, 0x158264, 0x7965C8, 0x586F95,
                                         0xC15213, 0x3470C9, 0x087F85, 0xB74D7C, 0x7C7530]

    static func approvedRGB(_ title: String) -> UInt32? {
        // Final sRGB values from the approved Mac prototype. Only match known series,
        // never the user's display alias, a topic, or a shared first word.
        let series = title.lowercased().filter { $0.isLetter || $0.isNumber }
        switch series {
        case "ocp", "ocpglobalsummit", "ocpapac", "ocpapacsummit", "ocpregionalsummit",
             "opencomputeprojectglobalsummit", "opencomputeprojectapacsummit",
             "opencomputeprojectregionalsummit", "opencomputeprojectregionalsummitocp":
            return 0x588021
        case "allinliquidity", "allinliquiditysummit": return 0x946E0F
        case "agenticaisummit", "berkeleyagenticaisummit", "berkeleyrdiagenticaisummit": return 0x1F72DE
        case "aiascent", "sequoiaaiascent", "sequoiacapitalaiascent": return 0x0D8561
        case "ycstartupschool", "ycombinatorstartupschool": return 0xBD5713
        case "frontierpioneer", "frontierpioneersymposium", "aasffrontierpioneersymposium": return 0x6868D5
        case "mistralainow", "mistralainowsummit", "mistralaiainowsummit": return 0xCD4714
        case "designmatters": return 0xC44D4D
        case "neurips", "neuralinformationprocessingsystems", "conferenceonneuralinformationprocessingsystems",
             "conferenceonneuralinformationprocessingsystemsneurips": return 0x915CC4
        case "wwdc", "applewwdc", "全球开发者大会wwdc", "苹果全球开发者大会",
             "appleworldwidedevelopersconference", "appleworldwidedevelopersconferencewwdc": return 0x646FB7
        default: return nil
        }
    }

    static func coverRGB(_ title: String) -> UInt32 {
        if let approved = approvedRGB(title) { return approved }
        // Preserve the existing palette assignment for unrecognized series.
        let fixed = ["OCP":0,"All-In":1,"Agentic":2,"AI":3,"Frontier":4,"YC":5,"Mistral":6,"Open":7,"Design":8,"Future":9]
        let index = fixed[String(title.prefix { $0 != " " })] ?? title.utf8.reduce(0) { ($0*31 + Int($1)) % coverPalette.count }
        return coverPalette[index]
    }
}
