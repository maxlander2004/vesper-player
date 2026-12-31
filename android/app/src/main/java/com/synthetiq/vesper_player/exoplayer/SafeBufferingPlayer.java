package com.synthetiq.vesper_player.exoplayer;

import androidx.media3.common.ForwardingPlayer;
import androidx.media3.common.Player;

/** Protect Android media sessions from invalid/absolute live buffer timestamps. */
public final class SafeBufferingPlayer extends ForwardingPlayer {
    private final int notificationPlayerId;

    public SafeBufferingPlayer(Player player) {
        super(player);
        notificationPlayerId = player.hashCode();
    }

    @Override
    public int getBufferedPercentage() {
        long duration = getDuration();
        long buffered = getBufferedPosition();
        // Media3 calculates and checked-casts before clamping, which can throw.
        if (duration < 0 || buffered < 0) return 0;
        if (duration == 0 || buffered >= duration) return 100;
        return (int) ((buffered / (double) duration) * 100.0);
    }

    @Override
    public int hashCode() {
        // Notification intents must still resolve the original ExoPlayer registry key.
        return notificationPlayerId;
    }
}