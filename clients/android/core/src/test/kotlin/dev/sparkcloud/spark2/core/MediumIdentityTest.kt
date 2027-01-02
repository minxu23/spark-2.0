package dev.sparkcloud.spark2.core

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MediumIdentityTest {
    @Test fun onlyMediumsWayThereAndBackMayLeaveTheSite() {
        val origin = "https://pub.example.net/story"
        val back = "redirectUrl=https%3A%2F%2Fpub.example.net%2Fstory"
        fun passes(address: String) = WebAddress.isMediumIdentity(address, origin)
        assertTrue(passes("https://medium.com/m/global-identity-2?$back"))
        assertFalse(passes("https://medium.com/m/global-identity-2?redirectUrl=https%3A%2F%2Fother.example.net%2F"))
        assertFalse(passes("https://medium.com/m/global-identity-2"))
        assertFalse(passes("https://medium.com/m/signin?$back"))
        assertFalse(passes("https://medium.example.org/m/global-identity-2?$back"))
        assertFalse(passes("http://medium.com/m/global-identity-2?$back"))
        assertTrue(WebAddress.isMedium("https://writer.medium.com/story"))
        assertFalse(WebAddress.isMedium(origin))
    }
}
