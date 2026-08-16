package dev.seanmusic.sound_engine.player;

import android.content.Context;
import android.os.Handler;
import android.os.SystemClock;
import androidx.media3.common.MediaItem;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.exoplayer.ExoPlayer;

/**
 * One crossfade in flight: a second, plain {@link ExoPlayer} playing the
 * incoming track, ramped in against the primary player being ramped out.
 *
 * Deliberately outside sound_engine's {@code DspChain} — two players summing
 * through one chain is exactly the race {@code DspChain}'s own class comment
 * warns against, and this sidesteps it by never routing the incoming track
 * through the chain at all. See {@code sound_engine.dart}'s own doc comment
 * for the fidelity that trades away: the incoming track plays flat for the
 * length of the fade, until it's the primary's turn to play it, chain and
 * all. Mixing itself needs nothing from this class beyond that: Android's own
 * audio mixer already sums whatever {@code AudioTrack}s are live, the same
 * way a notification sound plays over music from another app.
 *
 * Ramped on a {@link Handler} tick rather than a sample-accurate audio
 * callback — unlike WinRT's {@code AudioGraph}, nothing in the public
 * ExoPlayer/AudioTrack API hands this app a per-buffer hook to ramp gain
 * from. A tick every twentieth of a second is well under what a listener can
 * hear as a step, and everything here already has to run on the same main
 * thread {@link AudioPlayer} itself is driven from, so a periodic
 * {@code postDelayed} is the natural fit rather than a new thread.
 */
final class CrossfadeSession {
    private static final long TICK_MS = 16;
    private static final double HALF_PI = Math.PI / 2;

    private final ExoPlayer incoming;
    private final ExoPlayer primary;
    private final Handler handler;
    private final int targetIndex;
    private final long durationMs;
    private final float baseVolume;
    private final long startElapsedMs;
    private final Runnable tick = this::onTick;
    /** Told once, if the incoming stream fails before this session promotes it. */
    private final Runnable onFailed;
    private final Player.Listener incomingListener = new Player.Listener() {
        @Override
        public void onPlayerError(PlaybackException error) {
            // The incoming stream is a *second* connection to whatever URI the
            // primary's own playlist is already holding — for a plugin whose
            // address is single-use or session-bound (YouTube's signed
            // googlevideo URLs, notably) that duplicate connection is exactly
            // the kind of thing the service can refuse. Left unhandled, the
            // tick loop below has no idea this happened: it ramps toward a
            // player producing nothing (silence) and, at forceHandoff, seeks
            // the primary onto a position that was never actually reached.
            // Aborting here instead means the ordinary gapless advance — the
            // path that already works for this exact track outside a fade —
            // is what the queue falls back on.
            abort();
        }
    };
    private boolean finished;
    /** Whether [onTick] has already made its one readiness check. */
    private boolean readinessChecked;
    /** Whether the incoming player has reached {@link Player#STATE_READY} at least once. */
    private boolean incomingEverReady;
    private long lastIncomingPositionMs;
    private long lastIncomingProgressElapsedMs;

    /**
     * How long the incoming player is allowed to sit at the same playback
     * position once it has reached {@link Player#STATE_READY} before this
     * gives up on it. Reaching STATE_READY only proves the opening chunk
     * arrived — a duplicate connection to a single-use, signed address
     * (YouTube's googlevideo URLs, notably) can pass that and then have
     * every request after it throttled or refused, which looks like a
     * player that never advances rather than one that errors.
     */
    private static final long STALL_TIMEOUT_MS = 600;

    CrossfadeSession(
        Context context,
        ExoPlayer primary,
        String uri,
        long positionMs,
        int targetIndex,
        long durationMs,
        long fadeElapsedMs,
        Handler handler,
        Runnable onFailed
    ) {
        this.primary = primary;
        this.targetIndex = targetIndex;
        this.durationMs = durationMs;
        this.handler = handler;
        this.onFailed = onFailed;
        // Read once, up front: chasing a live change to the user's volume
        // slider mid-fade would need its own coordination, and a crossfade is
        // short enough that the setting cannot plausibly move under it.
        this.baseVolume = primary.getVolume();
        this.startElapsedMs = SystemClock.elapsedRealtime() - Math.max(0L, fadeElapsedMs);

        incoming = new ExoPlayer.Builder(context).build();
        incoming.addListener(incomingListener);
        if (positionMs > 0) {
            incoming.setMediaItem(MediaItem.fromUri(uri), positionMs);
        } else {
            incoming.setMediaItem(MediaItem.fromUri(uri));
        }
        incoming.setVolume(0f);
        incoming.prepare();
        incoming.setPlayWhenReady(true);

        handler.postDelayed(tick, TICK_MS);
    }

    /** Drops the fade because the incoming stream itself failed, restoring
     * the primary to full volume rather than leaving it ramped down toward a
     * track that isn't actually going to play. */
    private void abort() {
        if (finished) return;
        finish();
        onFailed.run();
    }

    /**
     * Tells this session the primary's own reported index just changed,
     * however it changed — a natural gapless advance or a manual seek that
     * happened to land on the same place. Returns true once this was the
     * fade's own target and the session has finished itself; the caller
     * should drop its reference either way once true comes back.
     */
    boolean notifyPrimaryIndex(int index) {
        if (finished || index != targetIndex) return false;
        syncPrimaryToIncomingPosition();
        finish();
        return true;
    }

    /**
     * Lands the primary's own copy of the target track at wherever the
     * incoming player actually reached, rather than at its own beginning.
     *
     * The primary's copy was never played — only preloaded — so left alone
     * it starts a handoff from position zero regardless of how much of the
     * track the audience already heard blended in during the fade. That
     * isn't a glitch, it's a second, audible take of the same intro. Called
     * from both ways this session can end successfully: {@link #forceHandoff}
     * and this natural-advance path both hand the primary a track it hasn't
     * actually started, and both need the same correction.
     */
    private void syncPrimaryToIncomingPosition() {
        // Always seeks, even when incomingPosition is 0 — forceHandoff relies
        // on this call to *switch* the primary to targetIndex at all when the
        // primary hasn't advanced there on its own yet; skipping the call for
        // a zero position would skip that switch too.
        primary.seekTo(targetIndex, incoming.getCurrentPosition());
    }

    private void onTick() {
        if (finished) return;
        final long elapsed = SystemClock.elapsedRealtime() - startElapsedMs;
        final float t = durationMs > 0
            ? Math.min(1f, (float) elapsed / (float) durationMs)
            : 1f;

        // A stream that can't tolerate the crossfade's duplicate connection
        // doesn't necessarily *error* — onPlayerError above only fires for a
        // hard refusal. Just as often the second connection is simply
        // throttled: it never errors, it just never buffers, and ramping
        // volume toward it regardless is how a fade goes silent rather than
        // failing loudly. If it isn't even ready by the fade's own midpoint,
        // it isn't going to make it — better to abort now, while the primary
        // is still audible, than ride the ramp all the way to a stream that
        // was never going to arrive.
        if (!readinessChecked && t >= 0.5f) {
            readinessChecked = true;
            if (incoming.getPlaybackState() != Player.STATE_READY) {
                abort();
                return;
            }
        }

        // Reaching STATE_READY only proves the opening chunk arrived — a
        // throttled duplicate connection can pass that check and then never
        // deliver another byte, which the state alone can't see. Watched
        // every tick, not once, because the stall can start at any point in
        // the fade, not just before the midpoint check above.
        if (incoming.getPlaybackState() == Player.STATE_READY) {
            final long positionMs = incoming.getCurrentPosition();
            final long nowElapsedMs = SystemClock.elapsedRealtime();
            if (!incomingEverReady) {
                incomingEverReady = true;
                lastIncomingPositionMs = positionMs;
                lastIncomingProgressElapsedMs = nowElapsedMs;
            } else if (positionMs != lastIncomingPositionMs) {
                lastIncomingPositionMs = positionMs;
                lastIncomingProgressElapsedMs = nowElapsedMs;
            } else if (nowElapsedMs - lastIncomingProgressElapsedMs > STALL_TIMEOUT_MS) {
                abort();
                return;
            }
        }

        // Equal-power rather than linear: a straight-line crossfade dips in
        // perceived loudness at the midpoint, because two signals at 0.5
        // gain each don't sum to one signal at full gain.
        final float outGain = (float) Math.cos(t * HALF_PI);
        final float inGain = (float) Math.sin(t * HALF_PI);
        primary.setVolume(baseVolume * outGain);
        incoming.setVolume(inGain);

        if (t >= 1f) {
            // The ramp finished before the primary's own gapless advance
            // caught up to it — force the handoff rather than leave the
            // primary sitting near-silent, still on the outgoing track,
            // waiting for an advance that may be seconds away yet.
            forceHandoff();
            return;
        }
        handler.postDelayed(tick, TICK_MS);
    }

    /** Hands off directly rather than waiting on the primary's own advance. */
    private void forceHandoff() {
        if (finished) return;
        syncPrimaryToIncomingPosition();
        finish();
    }

    private void finish() {
        if (finished) return;
        finished = true;
        handler.removeCallbacks(tick);
        primary.setVolume(baseVolume);
        incoming.removeListener(incomingListener);
        incoming.stop();
        incoming.release();
    }

    /** Drops this fade without promoting it — a fresh load or a manual seek
     * has no clean meaning for a track that hasn't taken over yet. */
    void cancel() {
        finish();
    }
}
