package eu.kanade.tachiyomi.source.model

@Suppress("UNUSED")
class SMangaUpdate(
    val fetchManga: (suspend () -> SManga?)? = null,
    val fetchChapters: (suspend () -> List<SChapter>?)? = null,
    val fetchRelatedMangas: (suspend () -> List<SManga>?)? = null,
) {
    private var _manga: SManga? = null
    private var _chapters: List<SChapter>? = null

    constructor(manga: SManga, chapters: List<SChapter>) : this(
        fetchManga = { manga },
        fetchChapters = { chapters },
    ) {
        _manga = manga
        _chapters = chapters
    }

    val manga: SManga
        get() = _manga ?: error("SMangaUpdate manga not yet resolved; call resolveManga()")

    val chapters: List<SChapter>
        get() = _chapters ?: error("SMangaUpdate chapters not yet resolved; call resolveChapters()")

    suspend fun resolveManga(): SManga? =
        _manga ?: fetchManga?.invoke()?.also { _manga = it }

    suspend fun resolveChapters(): List<SChapter>? =
        _chapters ?: fetchChapters?.invoke()?.also { _chapters = it }
}
