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
    /** Whether the incoming player has reached {@link Player#STATE_READY} at least once. */
    private boolean incomingEverReady;
    private long lastIncomingPositionMs;
    private long lastIncomingProgressElapsedMs;
    /**
     * Set the first time the incoming player's position is observed to have
     * actually moved — proof it is decoding, not just that it accepted the
     * connection. -1 until then.
     */
    private long firstProgressElapsedMs = -1;
    /**
     * Set once {@link #firstProgressElapsedMs} has held for
     * {@link #HEALTH_CONFIRM_MS} — the moment this session starts actually
     * moving either player's volume. -1 until then.
     */
    private long rampStartElapsedMs = -1;
    /** Whether this session is currently ramping the primary back up after an abort. */
    private boolean recovering;
    private long recoveryStartElapsedMs;
    private float recoveryStartVolume;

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

    /**
     * How long the incoming player must show continuous forward progress
     * before this session trusts it enough to start audibly ramping the
     * primary down. Without this, a connection that trickles just enough to
     * dodge {@link #STALL_TIMEOUT_MS} still drags the primary down to near
     * silence on a fixed clock while nothing is actually coming in — this is
     * the fix for that: the primary stays at full volume until there's real
     * proof, so a stream that never arrives costs nothing but silence that
     * was already there.
     */
    private static final long HEALTH_CONFIRM_MS = 150;

    /** How long the primary takes to ramp back to full volume after an abort,
     * once the fade already had it partway down when the incoming stream was
     * given up on. Replaces an instant volume snap, which is audible as a
     * pop precisely because the whole point of this class is that volume
     * changes here are supposed to be heard as a fade, not a jump. */
    private static final long RECOVERY_RAMP_MS = 200;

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
        // Negative fadeElapsedMs means "don't start the audible ramp for this
        // many more ms" — arming this session ahead of when the ramp should
        // actually begin, so the incoming player has time to become ready and
        // healthy while muted, rather than racing that readiness against the
        // ramp itself. No longer clamped to zero: a future startElapsedMs is
        // exactly what an early arm needs.
        this.startElapsedMs = SystemClock.elapsedRealtime() - fadeElapsedMs;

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

    /** Drops the fade because the incoming stream itself failed, ramping the
     * primary back to full volume rather than leaving it ramped down toward a
     * track that isn't actually going to play — or snapping it back in one
     * step, which is exactly as audible as the ramp down it undoes. */
    private void abort() {
        if (finished || recovering) return;
        recovering = true;
        recoveryStartElapsedMs = SystemClock.elapsedRealtime();
        recoveryStartVolume = primary.getVolume();
        incoming.setVolume(0f);
        handler.removeCallbacks(tick);
        handler.postDelayed(tick, TICK_MS);
    }

    /**
     * Tells this session the primary's own reported index just changed,
     * however it changed — a natural gapless advance or a manual seek that
     * happened to land on the same place. Returns true once this was the
     * fade's own target and the session has finished itself; the caller
     * should drop its reference either way once true comes back.
     */
    boolean notifyPrimaryIndex(int index) {
        // recovering means this session already gave up on the incoming
        // player — its position is no longer trustworthy to sync the primary
        // against, even if the primary's own advance happens to land on the
        // same index while the recovery ramp is still running.
        if (finished || recovering || index != targetIndex) return false;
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
        final long nowElapsedMs = SystemClock.elapsedRealtime();

        if (recovering) {
            final float recoveryT = RECOVERY_RAMP_MS > 0
                ? Math.min(1f, (float) (nowElapsedMs - recoveryStartElapsedMs) / (float) RECOVERY_RAMP_MS)
                : 1f;
            primary.setVolume(recoveryStartVolume + (baseVolume - recoveryStartVolume) * recoveryT);
            if (recoveryT >= 1f) {
                finish();
                onFailed.run();
                return;
            }
            handler.postDelayed(tick, TICK_MS);
            return;
        }

        // Reaching STATE_READY only proves the opening chunk arrived — a
        // throttled duplicate connection can pass that check and then never
        // deliver another byte, which the state alone can't see. Watched
        // every tick so a stall is caught whether it starts before or after
        // this session has started ramping the primary down.
        if (incoming.getPlaybackState() == Player.STATE_READY) {
            final long positionMs = incoming.getCurrentPosition();
            if (!incomingEverReady) {
                incomingEverReady = true;
                lastIncomingPositionMs = positionMs;
                lastIncomingProgressElapsedMs = nowElapsedMs;
            } else if (positionMs != lastIncomingPositionMs) {
                lastIncomingPositionMs = positionMs;
                lastIncomingProgressElapsedMs = nowElapsedMs;
                if (firstProgressElapsedMs < 0) firstProgressElapsedMs = nowElapsedMs;
            } else if (nowElapsedMs - lastIncomingProgressElapsedMs > STALL_TIMEOUT_MS) {
                abort();
                return;
            }
        }

        final boolean healthy = firstProgressElapsedMs >= 0
            && nowElapsedMs - firstProgressElapsedMs >= HEALTH_CONFIRM_MS;

        if (!healthy) {
            // Nothing has proven itself yet — hold the primary at full
            // volume rather than ramping it down on a fixed clock toward a
            // stream that might never arrive. Once this session's whole
            // window has passed without that proof, there's no time left to
            // fade audibly anyway: abort and let the ordinary gapless
            // advance, which never depended on this second connection, take
            // over instead.
            if (nowElapsedMs - startElapsedMs >= durationMs) {
                abort();
                return;
            }
            handler.postDelayed(tick, TICK_MS);
            return;
        }

        if (nowElapsedMs < startElapsedMs) {
            // Healthy and warmed up already, but arrived early — this session
            // was armed PlayerController.crossfadePrepareLead ahead of when
            // the audible ramp should actually start. Hold both players
            // exactly where they already are rather than beginning the fade
            // before its intended window, and check back next tick.
            handler.postDelayed(tick, TICK_MS);
            return;
        }

        if (rampStartElapsedMs < 0) rampStartElapsedMs = nowElapsedMs;

        // Runs over whatever time is left until this session's original
        // deadline, not the full configured duration — confirming health
        // itself eats into the window, and a fast fade over what's left
        // reaches the same handoff point rather than running long past it.
        final long rampBudgetMs = Math.max(50L, (startElapsedMs + durationMs) - rampStartElapsedMs);
        final float t = Math.min(1f, (float) (nowElapsedMs - rampStartElapsedMs) / (float) rampBudgetMs);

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
