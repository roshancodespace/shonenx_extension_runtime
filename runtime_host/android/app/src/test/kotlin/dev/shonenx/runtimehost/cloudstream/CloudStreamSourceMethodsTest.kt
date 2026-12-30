package dev.shonenx.runtimehost.cloudstream

import com.lagradost.cloudstream3.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

@Suppress("DEPRECATION_ERROR")
class CloudStreamSourceMethodsTest {
    private fun methods(response: LoadResponse) = CloudStreamSourceMethods(
        object : MainAPI() {
            override suspend fun load(url: String): LoadResponse = response
        }
    )

    @Test
    fun animeEpisodesAreSentOnceWithPlaybackData() = runBlocking {
        val response = AnimeLoadResponse(
            name = "Series",
            url = "https://example.com/series",
            apiName = "Test",
            type = TvType.Anime,
            episodes = mutableMapOf(
                DubStatus.Subbed to (1..500).map { Episode("episode-$it", episode = it, season = 2) }
            )
        )
        val detail = methods(response).getDetails(response.url)
        val episodes = detail["episodes"] as List<*>
        assertEquals(500, episodes.size)
        val first = episodes.first() as Map<*, *>
        assertEquals("episode-1", first["url"])
        assertEquals(1.0, first["episodeNumber"])
        assertEquals(2, first["season"])
        assertEquals("Subbed", first["scanlator"])
        val extra = detail["extraData"] as Map<*, *>
        assertFalse(extra.containsKey("episodes"))
        assertEquals("Test", extra["apiName"])
    }

    @Test
    fun movieEpisodeUsesPlaybackUrl() = runBlocking {
        val response = MovieLoadResponse(
            name = "Movie",
            url = "https://example.com/movie",
            apiName = "Test",
            type = TvType.Movie,
            dataUrl = "playback-data"
        )
        val detail = methods(response).getDetails(response.url)
        val episode = (detail["episodes"] as List<*>).single() as Map<*, *>
        assertEquals("playback-data", episode["url"])
        assertEquals(1.0, episode["episodeNumber"])
    }
}
