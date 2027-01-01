package com.fqapp.fqapp

import androidx.media3.common.C
import org.junit.Assert.assertEquals
import org.junit.Test

class ListeningFocusTest {
    @Test fun media3DucksOrdinaryListeningUnlessPauseIsRequested() {
        val player = PlayerBuildOptions(audioOnly = true)
        assertEquals(C.AUDIO_CONTENT_TYPE_MUSIC, player.audioContentType(false))
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, player.audioContentType(true))
    }

    @Test fun sessionOwnedNarrationClipsKeepSpeechAttributes() {
        val clip = PlayerBuildOptions(audioOnly = true, narrationOwner = "reader")
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, clip.audioContentType(false))
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, clip.audioContentType(true))
    }
}
