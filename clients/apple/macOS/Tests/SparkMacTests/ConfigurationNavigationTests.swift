import Testing
@testable import SparkMac

@MainActor
struct ConfigurationNavigationTests {
    @Test func returnRestoresReadingStateAndKeepsEachWorkspaceIndependent() {
        let reader = Workspace()
        reader.go(.library)
        reader.open(reader.evidence)
        reader.toggleInspector(.notes)
        reader.location = 12
        let readerRoute = reader.route

        let review = Workspace()
        review.go(.review)
        review.focus = true
        let reviewRoute = review.route

        let readerReturn = ConfigurationReturn(reader)
        reader.route = Destination(space: .profile)
        reader.location = nil
        let reviewReturn = ConfigurationReturn(review)
        review.focus = false
        review.route = Destination(space: .profile)

        readerReturn.restore(in: reader)
        #expect(reader.route == readerRoute)
        #expect(reader.location == 12)
        #expect(reader.canGoBack)
        #expect(review.route.space == .profile)

        reviewReturn.restore(in: review)
        #expect(review.route == reviewRoute)
        #expect(review.focus)
        #expect(reader.route == readerRoute)

        reader.back()
        #expect(reader.route == Destination(space: .library))
    }
}
