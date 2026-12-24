import Foundation
import Testing
@testable import SparkMac

struct SinglePreviewCostTests {
    private var payload: [String: Any] {
        ["service":"team", "video":"abcdefghijk", "allowAudio":false,
         "policy":"captions_only", "result":"private", "remaining":1,
         "paidModel":false, "modelCost":0, "audioUploadBytes":0]
    }

    private func allowed(_ fields: [String: Any], audio: Bool = false) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: fields),
              let plan = try? JSONDecoder().decode(ServiceConnection.Preview.self, from: data)
        else { return false }
        return plan.permits(service:"team", video:"abcdefghijk", audio:audio)
    }

    @Test func requiresEveryField() {
        #expect(allowed(payload))
        for key in payload.keys {
            var fields = payload
            fields.removeValue(forKey:key)
            #expect(!allowed(fields))
        }
    }

    @Test func rejectsUnsafePreview() {
        let changes: [String: Any] = ["service":"cloud", "video":"other", "result":"shared",
            "paidModel":true, "modelCost":0.1, "audioUploadBytes":1, "remaining":0,
            "policy":"unknown", "allowAudio":true]
        for (key, value) in changes {
            var fields = payload
            fields[key] = value
            #expect(!allowed(fields))
        }
    }

    @Test func acceptsOnlyTheModelThatTheMemberPaysFor() {
        var fields = payload
        fields["paidModel"] = true
        fields["model"] = "some/model"
        #expect(!allowed(fields))
        fields["payer"] = "service"
        #expect(!allowed(fields))
        fields["payer"] = "member"
        #expect(allowed(fields))
        fields["model"] = ""
        #expect(!allowed(fields))
        fields["model"] = "some/model"
        fields["modelCost"] = 1
        #expect(!allowed(fields))
    }

    @Test func requiresMatchingCaptionPolicy() {
        var fields = payload
        fields["policy"] = "captions_then_confirmed_absence"
        #expect(!allowed(fields))
        fields["allowAudio"] = true
        #expect(allowed(fields, audio:true))
        #expect(!allowed(fields))
        fields["policy"] = "captions_only"
        #expect(!allowed(fields, audio:true))
    }
}
