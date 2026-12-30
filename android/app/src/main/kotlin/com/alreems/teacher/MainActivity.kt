package com.alreems.teacher

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.NonNull
import io.agora.rtc2.ChannelMediaOptions
import io.agora.rtc2.Constants
import io.agora.rtc2.IRtcEngineEventHandler
import io.agora.rtc2.RtcEngine
import io.agora.rtc2.RtcEngineConfig
import io.agora.rtc2.ScreenCaptureParameters
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * MainActivity hosting the Flutter WebView shell plus the native Kotlin bridge
 * for Android MediaProjection + Agora Native Android SDK screen publishing.
 */
class MainActivity : FlutterActivity() {

    companion object {
        private const val TAG = "AlreemsScreenShare"
        private const val METHOD_CHANNEL = "com.alreems.teacher/screen_share"
        private const val EVENT_CHANNEL = "com.alreems.teacher/screen_share_events"
        private const val REQUEST_CODE_MEDIA_PROJECTION = 9104
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null

    private var rtcEngine: RtcEngine? = null
    private var pendingChannelName: String? = null
    private var pendingAppId: String? = null
    private var pendingToken: String? = null
    private var pendingUid: Int = 0

    @Volatile
    private var currentState: String = "idle"
    private var activeChannelName: String? = null
    private var activeUid: Int? = null
    private var pendingStartResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            METHOD_CHANNEL
        ).setMethodCallHandler { call, result ->
            handleMethodCall(call, result)
        }

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EVENT_CHANNEL
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })

        ScreenCaptureService.onStopRequested = {
            mainHandler.post {
                stopScreenShareInternal(emitStopped = true)
            }
        }
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startScreenShare" -> {
                val appId = call.argument<String>("appId")?.trim().orEmpty()
                val channelName = call.argument<String>("channelName")?.trim().orEmpty()
                val uid = call.argument<Number>("uid")?.toInt() ?: 0
                val token = call.argument<String>("token")?.trim()

                if (appId.isEmpty() || channelName.isEmpty() || uid <= 0) {
                    result.error(
                        "INVALID_ARGS",
                        "appId, channelName, and positive uid are required",
                        null
                    )
                    return
                }

                if (currentState == "active" || currentState == "starting" || currentState == "permission_required") {
                    result.success(buildStatusMap("Screen sharing is already running or starting"))
                    return
                }

                pendingAppId = appId
                pendingChannelName = channelName
                pendingUid = uid
                pendingToken = if (token.isNullOrEmpty()) null else token
                pendingStartResult = result

                requestMediaProjectionConsent()
            }

            "stopScreenShare" -> {
                stopScreenShareInternal(emitStopped = true)
                result.success(buildStatusMap("Screen sharing stopped"))
            }

            "getScreenShareStatus" -> {
                result.success(buildStatusMap(null))
            }

            else -> result.notImplemented()
        }
    }

    /**
     * Always prompts Android's system MediaProjection consent dialog for each session.
     * Never attempts to bypass user consent.
     */
    private fun requestMediaProjectionConsent() {
        try {
            currentState = "permission_required"
            emitEvent("screenSharePermissionRequired", null, "Waiting for screen-capture permission")

            val projectionManager =
                getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val captureIntent = projectionManager.createScreenCaptureIntent()
            @Suppress("DEPRECATION")
            startActivityForResult(captureIntent, REQUEST_CODE_MEDIA_PROJECTION)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to launch MediaProjection consent dialog", e)
            currentState = "failed"
            emitEvent("screenShareFailed", "PERMISSION_DIALOG_ERROR", "Could not request screen-capture permission.")
            pendingStartResult?.success(buildStatusMap("Could not request screen-capture permission."))
            pendingStartResult = null
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode != REQUEST_CODE_MEDIA_PROJECTION) {
            return
        }

        if (resultCode != Activity.RESULT_OK || data == null) {
            Log.i(TAG, "User cancelled screen-capture permission")
            currentState = "idle"
            clearPending()
            emitEvent("screenShareFailed", "PERMISSION_DENIED", "Screen sharing permission was cancelled.")
            pendingStartResult?.success(buildStatusMap("Screen sharing permission was cancelled."))
            pendingStartResult = null
            return
        }

        val appId = pendingAppId
        val channelName = pendingChannelName
        val uid = pendingUid
        val token = pendingToken

        if (appId.isNullOrEmpty() || channelName.isNullOrEmpty() || uid <= 0) {
            currentState = "failed"
            emitEvent("screenShareFailed", "INVALID_STATE", "Missing session configuration for screen sharing.")
            pendingStartResult?.success(buildStatusMap("Missing session configuration."))
            pendingStartResult = null
            return
        }

        // Android 14+/15+ requires the mediaProjection foreground service to be running
        // BEFORE MediaProjection / Agora screen capture starts.
        ScreenCaptureService.start(applicationContext)
        currentState = "starting"

        // Slight delay ensures the foreground service finishes startForeground() before Agora starts capture.
        mainHandler.postDelayed({
            startAgoraScreenCapture(appId, channelName, uid, token)
        }, 250)
    }

    private fun startAgoraScreenCapture(
        appId: String,
        channelName: String,
        uid: Int,
        token: String?
    ) {
        try {
            destroyEngine()

            val config = RtcEngineConfig().apply {
                mContext = applicationContext
                mAppId = appId
                mChannelProfile = Constants.CHANNEL_PROFILE_LIVE_BROADCASTING
                mEventHandler = rtcEventHandler
            }

            val engine = RtcEngine.create(config)
            rtcEngine = engine

            // Completely prevent the native screen-share engine from opening Android's
            // hardware microphone (AudioRecord) or stealing AudioFocus from the WebView mic.
            engine.setParameters("{\"che.audio.keep.audiosession\":false}")
            engine.setExternalAudioSource(true, 48000, 1)
            engine.disableAudio()
            engine.enableLocalAudio(false)
            engine.muteLocalAudioStream(true)
            engine.muteAllRemoteAudioStreams(true)
            engine.enableVideo()

            val captureParams = ScreenCaptureParameters().apply {
                captureVideo = true
                captureAudio = false
                videoCaptureParameters.apply {
                    framerate = 15
                    bitrate = 1500
                }
            }

            val captureCode = engine.startScreenCapture(captureParams)
            if (captureCode != 0) {
                Log.e(TAG, "Agora startScreenCapture failed with code=$captureCode")
                cleanupAfterFailure("SCREEN_CAPTURE_ERROR_$captureCode", "Failed to start native screen capture.")
                return
            }

            val mediaOptions = ChannelMediaOptions().apply {
                channelProfile = Constants.CHANNEL_PROFILE_LIVE_BROADCASTING
                clientRoleType = Constants.CLIENT_ROLE_BROADCASTER
                publishCameraTrack = false
                publishMicrophoneTrack = false
                publishScreenCaptureVideo = true
                publishScreenCaptureAudio = false
                autoSubscribeAudio = false
                autoSubscribeVideo = false
            }

            activeChannelName = channelName
            activeUid = uid

            val joinCode = engine.joinChannel(token, channelName, uid, mediaOptions)
            if (joinCode != 0) {
                Log.e(TAG, "Agora joinChannel failed with code=$joinCode")
                cleanupAfterFailure("JOIN_CHANNEL_ERROR_$joinCode", "Failed to join live class channel for screen sharing.")
                return
            }

            Log.i(TAG, "Joining channel for native screen share (uid=$uid)")
            pendingStartResult?.success(buildStatusMap("Starting native screen share..."))
            pendingStartResult = null
        } catch (e: Exception) {
            Log.e(TAG, "Unexpected error starting Agora screen share", e)
            cleanupAfterFailure("START_EXCEPTION", "Unexpected error starting screen share.")
        }
    }

    private fun stopScreenShareInternal(emitStopped: Boolean) {
        if (currentState == "idle" && rtcEngine == null && !ScreenCaptureService.isRunning) {
            return
        }

        currentState = "stopping"
        try {
            rtcEngine?.stopScreenCapture()
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping screen capture", e)
        }
        try {
            rtcEngine?.leaveChannel()
        } catch (e: Exception) {
            Log.w(TAG, "Error leaving channel", e)
        }
        destroyEngine()

        if (ScreenCaptureService.isRunning) {
            ScreenCaptureService.stop(applicationContext)
        }

        currentState = "idle"
        activeChannelName = null
        activeUid = null
        clearPending()

        if (emitStopped) {
            emitEvent("screenShareStopped", null, "Screen sharing stopped")
        }
    }

    private fun cleanupAfterFailure(code: String, message: String) {
        stopScreenShareInternal(emitStopped = false)
        currentState = "failed"
        emitEvent("screenShareFailed", code, message)
        pendingStartResult?.success(buildStatusMap(message))
        pendingStartResult = null
    }

    private fun destroyEngine() {
        val engine = rtcEngine
        rtcEngine = null
        if (engine != null) {
            try {
                RtcEngine.destroy()
            } catch (e: Exception) {
                Log.w(TAG, "Error destroying Agora engine", e)
            }
        }
    }

    private fun clearPending() {
        pendingAppId = null
        pendingChannelName = null
        pendingUid = 0
        pendingToken = null
    }

    private val rtcEventHandler = object : IRtcEngineEventHandler() {
        override fun onJoinChannelSuccess(channel: String?, uid: Int, elapsed: Int) {
            mainHandler.post {
                Log.i(TAG, "Native screen share joined channel successfully (uid=$uid)")
                currentState = "active"
                activeChannelName = channel ?: activeChannelName
                activeUid = uid
                emitEvent("screenShareStarted", null, "Screen sharing is live")
            }
        }

        override fun onLocalVideoStateChanged(
            source: Constants.VideoSourceType?,
            state: Int,
            error: Int
        ) {
            // Detect user revoking MediaProjection or capture failure on Android / Samsung One UI.
            if (source == Constants.VideoSourceType.VIDEO_SOURCE_SCREEN_PRIMARY &&
                state == Constants.LOCAL_VIDEO_STREAM_STATE_FAILED
            ) {
                mainHandler.post {
                    Log.e(TAG, "Screen capture local video failed (error=$error)")
                    cleanupAfterFailure("CAPTURE_FAILED_$error", "Screen capture stopped or permission was revoked.")
                }
            }
        }

        override fun onConnectionStateChanged(state: Int, reason: Int) {
            mainHandler.post {
                if (state == Constants.CONNECTION_STATE_DISCONNECTED ||
                    state == Constants.CONNECTION_STATE_FAILED
                ) {
                    if (currentState == "active" || currentState == "starting") {
                        Log.w(TAG, "Agora screen-share connection state=$state reason=$reason")
                        emitEvent(
                            "screenShareDisconnected",
                            "CONN_REASON_$reason",
                            "Screen share connection interrupted."
                        )
                    }
                }
            }
        }

        override fun onError(err: Int) {
            mainHandler.post {
                Log.e(TAG, "Agora RTC error code=$err")
                if (err == Constants.ERR_TOKEN_EXPIRED || err == Constants.ERR_INVALID_TOKEN) {
                    cleanupAfterFailure("TOKEN_ERROR_$err", "Screen share session token expired or invalid.")
                }
            }
        }

        override fun onTokenPrivilegeWillExpire(token: String?) {
            mainHandler.post {
                Log.w(TAG, "Agora screen-share token will expire soon")
                emitEvent(
                    "screenShareDisconnected",
                    "TOKEN_EXPIRING",
                    "Screen share token is about to expire."
                )
            }
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // Agora automatically adapts MediaProjection virtual display resolution on rotation.
        Log.d(TAG, "Device orientation changed: ${newConfig.orientation}")
    }

    override fun onDestroy() {
        ScreenCaptureService.onStopRequested = null
        stopScreenShareInternal(emitStopped = false)
        super.onDestroy()
    }

    private fun buildStatusMap(message: String?): Map<String, Any?> {
        return mapOf(
            "state" to currentState,
            "active" to (currentState == "active"),
            "channelName" to activeChannelName,
            "uid" to activeUid,
            "message" to message
        )
    }

    private fun emitEvent(event: String, code: String?, message: String?) {
        val payload = hashMapOf<String, Any?>(
            "event" to event,
            "state" to currentState,
            "active" to (currentState == "active"),
            "channelName" to activeChannelName,
            "uid" to activeUid
        )
        if (code != null) payload["code"] = code
        if (message != null) payload["message"] = message
        eventSink?.success(payload)
    }
}
