package com.hiddify.hiddify

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel

class LogHandler : FlutterPlugin {

    companion object {
        const val TAG = "A/LogHandler"
        const val SERVICE_LOGS = "com.hiddify.app/service.logs"
    }

    private var logsChannel: EventChannel? = null

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        val channel = EventChannel(flutterPluginBinding.binaryMessenger, SERVICE_LOGS)
        logsChannel = channel
        channel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val activity = MainActivity.instance ?: return
                events?.success(activity.logList)
                activity.logCallback = {
                    events?.success(activity.logList)
                }
            }

            override fun onCancel(arguments: Any?) {
                MainActivity.instance?.logCallback = null
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        MainActivity.instance?.logCallback = null
        logsChannel?.setStreamHandler(null)
        logsChannel = null
    }
}
