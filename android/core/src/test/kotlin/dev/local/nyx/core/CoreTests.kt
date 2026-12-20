package dev.local.nyx.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class FormattingTests {
    @Test fun clock() {
        assertEquals("0:00", TimeFormat.clock(0.0))
        assertEquals("0:09", TimeFormat.clock(9.9))
        assertEquals("4:05", TimeFormat.clock(245.0))
        assertEquals("1:02:03", TimeFormat.clock(3723.0))
        assertEquals("+0:12", TimeFormat.delta(12.0))
        assertEquals("-1:05", TimeFormat.delta(-65.0))
    }

    @Test fun size() {
        assertNull(SizeFormat.string(0))
        assertEquals("96 KB", SizeFormat.string(96 * 1024))
        assertEquals("820 MB", SizeFormat.string(820L * 1_048_576))
        assertEquals("1.2 GB", SizeFormat.string((1.2 * 1_073_741_824).toLong()))
    }

    @Test fun resolution() {
        assertEquals("1080p", ResolutionLabel.label(1920, 1080))
        assertEquals("1080p", ResolutionLabel.label(1080, 1920))
        assertEquals("4K", ResolutionLabel.label(3840, 2160))
        assertEquals("720p", ResolutionLabel.label(1280, 720))
        assertEquals("360p", ResolutionLabel.label(640, 360))
        assertNull(ResolutionLabel.label(0, 0))
    }
}

class LibraryTests {
    private fun entry(id: String, title: String = id, duration: Double = 60.0, size: Long = 1, added: Long = 0, played: Long? = null) =
        LibraryEntry(id, title, duration, size, added, played)

    @Test fun shortClipsAndHiddenAreFilteredOut() {
        val list = listOf(entry("a", duration = 3.0), entry("b"), entry("c", duration = 0.0), entry("d"))
        val result = LibraryArrange.arrange(list, LibrarySortOrder.NEWEST, ShortClipFilter.DEFAULT, setOf("d"))
        assertEquals(setOf("b", "c"), result.map { it.id }.toSet())
    }

    @Test fun nameSortIsNatural() {
        val list = listOf(entry("1", "第10集"), entry("2", "第2集"), entry("3", "第1集"))
        assertEquals(listOf("第1集", "第2集", "第10集"), LibraryArrange.sort(list, LibrarySortOrder.NAME).map { it.title })
    }

    @Test fun tiesFallBackToNewestThenId() {
        val list = listOf(entry("b", added = 1), entry("a", added = 1), entry("c", added = 5))
        assertEquals(listOf("c", "a", "b"), LibraryArrange.sort(list, LibrarySortOrder.LONGEST).map { it.id })
    }

    @Test fun recentlyPlayedPutsUnplayedLast() {
        val list = listOf(entry("a"), entry("b", played = 10), entry("c", played = 20))
        assertEquals(listOf("c", "b", "a"), LibraryArrange.sort(list, LibrarySortOrder.RECENTLY_PLAYED).map { it.id })
    }

    @Test fun toggleAll() {
        assertEquals(setOf("a", "b"), LibraryArrange.toggleAll(setOf("a"), listOf("a", "b")))
        assertEquals(emptySet(), LibraryArrange.toggleAll(setOf("a", "b"), listOf("a", "b")))
    }

    @Test fun importNaming() {
        assertEquals("a.mp4", ImportNaming.uniqueName("a.mp4", emptySet()))
        assertEquals("a 3.mp4", ImportNaming.uniqueName("a.mp4", setOf("a.mp4", "a 2.mp4")))
    }

    @Test fun thumbnailKeyIsStable() {
        val a = ThumbnailKey.fileName("x", 10, 1.0)
        assertEquals(a, ThumbnailKey.fileName("x", 10, 1.0))
        assertTrue(a != ThumbnailKey.fileName("x", 11, 1.0))
        assertTrue(ThumbnailKey.choiceFileName("x", 10, 1.0).startsWith("pick-"))
        // FNV-1a 64 of "" is cbf29ce484222325
        assertEquals("cbf29ce484222325", ThumbnailKey.hash(""))
    }
}

class PlaybackTests {
    @Test fun progress() {
        assertNull(PlaybackProgress.positionToStore(0.0, 100.0))
        assertNull(PlaybackProgress.positionToStore(99.5, 100.0))
        assertEquals(50.0, PlaybackProgress.positionToStore(50.0, 100.0))
        assertNull(PlaybackProgress.fraction(99.0, 100.0))
        assertEquals(0.5, PlaybackProgress.fraction(50.0, 100.0))
    }

    @Test fun doubleTapAccumulates() {
        val acc = DoubleTapAccumulator()
        assertEquals(10, acc.register(true))
        assertEquals(20, acc.register(true))
        assertEquals(-10, acc.register(false))
        acc.reset()
        assertEquals(0, acc.total)
    }

    @Test fun orientation() {
        assertEquals(PlayerOrientation.LANDSCAPE, PlayerOrientation.initial(VideoShape.of(1920, 1080)))
        assertEquals(PlayerOrientation.PORTRAIT, PlayerOrientation.initial(VideoShape.of(1080, 1920)))
        assertEquals("竖屏", PlayerOrientation.LANDSCAPE.buttonTitle)
        assertEquals(PanAxis.HORIZONTAL, PanAxis.decide(10.0, 2.0))
        assertEquals(PanAxis.VERTICAL, PanAxis.decide(0.0, 0.0, 1.0, 5.0))
    }
}

class BrightnessTests {
    @Test fun levels() {
        assertEquals(110, BrightnessLevel.total(80, 200.0, 200))
        assertEquals(0, BrightnessLevel.total(10, -500.0, 200))
        assertEquals(1.0, BrightnessLevel.screenBrightness(150))
        assertEquals(0.5, BrightnessLevel.boostStrength(150))
        assertEquals(150, BrightnessLevel.total(1.0, 0.5))
    }

    @Test fun boostKeepsBlackAndBrightens() {
        val black = BrightnessBoost.apply(0.0, 0.0, 0.0, 1.0)
        assertEquals(0.0, black[0], 1e-9)
        val mid = BrightnessBoost.apply(0.4, 0.4, 0.4, 1.0)
        assertTrue(mid[0] > 0.5 && mid[0] <= 1.0)
        val none = BrightnessBoost.apply(0.4, 0.4, 0.4, 0.0)
        assertEquals(0.4, none[0], 1e-6)
        val cube = BrightnessBoost.cube(0.5, 4)
        assertEquals(4, cube.size)
        assertEquals(0xFF000000.toInt(), cube[0][0][0])
    }
}

class ThumbnailTests {
    @Test fun candidateTimesStayInside() {
        val times = ThumbnailPicker.candidateTimes(100.0)
        assertEquals(8, times.size)
        assertEquals(8.0, times.first(), 1e-9)
        assertEquals(72.0, times.last(), 1e-9)
        val choices = ThumbnailPicker.choiceTimes(100.0, batch = 1)
        assertEquals(12, choices.size)
        assertTrue(choices.all { it in 0.0..99.95 })
    }

    @Test fun nearbyTimes() {
        val times = ThumbnailPicker.nearbyTimes(0.1, 0.5, 5, 10.0)
        assertEquals(0.0, times.first(), 1e-9)
        assertTrue(times.zipWithNext().all { (a, b) -> b > a })
    }

    @Test fun blackFrameIsNotUsable() {
        val black = IntArray(64 * 36) { 0xFF000000.toInt() }
        assertFalse(ThumbnailPicker.isUsable(ThumbnailPicker.metrics(black, 64, 36)))
        val noisy = IntArray(64 * 36) { i ->
            val v = (i * 7919 % 200) + 30
            (0xFF shl 24) or (v shl 16) or (((v * 3) % 255) shl 8) or ((v * 5) % 255)
        }
        assertTrue(ThumbnailPicker.isUsable(ThumbnailPicker.metrics(noisy, 64, 36)))
    }

    @Test fun sharpestPrefersMiddleOnTie() {
        assertEquals(2, ThumbnailPicker.sharpestIndex(listOf(1.0, 1.0, 1.0, 1.0, 1.0), List(5) { true }))
        assertEquals(4, ThumbnailPicker.sharpestIndex(listOf(1.0, 1.0, 1.0, 1.0, 5.0), List(5) { true }))
        assertEquals(0, ThumbnailPicker.sharpestIndex(listOf(1.0, 9.0), listOf(true, false)))
    }
}

class ScrubbingTests {
    @Test fun slowSwipeIsExact() {
        val core = ScrubCore()
        core.start()
        var t = 0.0
        var exactCount = 0
        for (i in 1..30) {
            t += 0.016
            core.scrub(i * 0.1, t)
            core.frame(t, false)?.let { if (it.exact) exactCount++ }
        }
        assertTrue(exactCount > 20)
    }

    @Test fun settleSendsExactSeek() {
        val core = ScrubCore()
        core.start(ScrubSource.SEEK_BAR)
        // 很快地拖：会走关键帧
        var t = 0.0
        var last: SeekCommand? = null
        for (i in 1..20) {
            t += 0.016
            core.scrub(i * 20.0, t)
            core.frame(t, false)?.let { last = it }
        }
        assertNotNull(last)
        assertFalse(last!!.exact)
        // 手停 0.1 秒：补一次精确
        val settled = core.frame(t + 0.1, false)
        assertNotNull(settled)
        assertTrue(settled.exact)
        assertEquals(400.0, settled.time)
        assertNull(core.finish(400.0))
    }

    @Test fun finishSendsFinalExact() {
        val core = ScrubCore()
        core.start()
        core.scrub(5.0, 0.0)
        val command = core.finish(6.0)
        assertEquals(SeekCommand(6.0, true), command)
        assertFalse(core.isActive)
    }

    @Test fun seekInFlightWaits() {
        val core = ScrubCore()
        core.start()
        core.scrub(5.0, 0.0)
        assertNull(core.frame(0.0, true))
        assertEquals(5.0, core.frame(0.01, false)?.time)
    }

    @Test fun seekBarCeiling() {
        val policy = ScrubSeekPolicy()
        policy.keyFrameInterval = 10.0
        assertTrue(policy.exactLimit(true) > 100)
        policy.ceiling = 60.0
        assertEquals(60.0, policy.exactLimit(true))
    }

    @Test fun keyFrameEstimate() {
        assertEquals(10.0, KeyFrameInterval.estimate(listOf(0.0, 10.0, 20.0), 30.0)!!, 1e-9)
        assertNull(KeyFrameInterval.estimate(emptyList(), 10.0))
    }

    @Test fun fineScrub() {
        assertEquals(0, FineScrub.level(10.0))
        assertEquals(2, FineScrub.level(120.0))
        assertEquals("1/4 精调", FineScrub.label(1))
        assertEquals("逐帧精调", FineScrub.label(3))
        assertEquals(30.0, SwipeSeek.target(0.0, 50.0, 100.0, 100.0))
    }
}
