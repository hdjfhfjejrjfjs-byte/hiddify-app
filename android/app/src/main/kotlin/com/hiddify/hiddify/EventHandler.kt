package com.hiddify.hiddify

import android.os.Looper
import android.util.Log
import androidx.lifecycle.LiveData
import androidx.lifecycle.MutableLiveData
import androidx.lifecycle.Observer
import com.hiddify.hiddify.constant.Alert
import com.hiddify.hiddify.constant.Status
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.JSONMethodCodec

class EventHandler : FlutterPlugin {

    companion object {
        const val TAG = "A/EventHandler"
        const val SERVICE_STATUS = "com.hiddify.app/service.status"
        const val SERVICE_ALERTS = "com.hiddify.app/service.alerts"
    }

    private var statusChannel: EventChannel? = null
    private var alertsChannel: EventChannel? = null

    private var statusObserver: Observer<Status>? = null
    private var observedStatus: LiveData<Status>? = null

    private var alertsObserver: Observer<ServiceEvent?>? = null
    private var observedAlerts: MutableLiveData<ServiceEvent?>? = null

    private fun removeStatusObserver() {
        statusObserver?.let { observedStatus?.removeObserver(it) }
        statusObserver = null
        observedStatus = null
    }

    private fun removeAlertsObserver() {
        alertsObserver?.let { observedAlerts?.removeObserver(it) }
        alertsObserver = null
        observedAlerts = null
    }

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        statusChannel = EventChannel(flutterPluginBinding.binaryMessenger, SERVICE_STATUS, JSONMethodCodec.INSTANCE)
        alertsChannel = EventChannel(flutterPluginBinding.binaryMessenger, SERVICE_ALERTS, JSONMethodCodec.INSTANCE)

        statusChannel!!.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                removeStatusObserver()
                val liveData = MainActivity.instance?.serviceStatus ?: return
                val observer = Observer<Status> { status ->
                    Log.d(TAG, "new status: $status")
                    events?.success(mapOf("status" to status.name))
                }
                statusObserver = observer
                observedStatus = liveData
                liveData.observeForever(observer)
            }

            override fun onCancel(arguments: Any?) {
                removeStatusObserver()
            }
        })

        alertsChannel!!.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                removeAlertsObserver()
                val liveData = MainActivity.instance?.serviceAlerts ?: return
                val observer = Observer<ServiceEvent?> { event ->
                    if (event == null) return@Observer
                    Log.d(TAG, "new alert: $event")
                    val map = buildMap<String, String> {
                        put("status", event.status.name)
                        event.alert?.name?.let { put("alert", it) }
                        event.message?.let { put("message", it) }
                    }
                    events?.success(map)
                    if (Looper.myLooper() == Looper.getMainLooper()) {
                        liveData.value = null
                    } else {
                        liveData.postValue(null)
                    }
                }
                alertsObserver = observer
                observedAlerts = liveData
                liveData.observeForever(observer)
            }

            override fun onCancel(arguments: Any?) {
                removeAlertsObserver()
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        removeStatusObserver()
        statusChannel?.setStreamHandler(null)
        statusChannel = null
        removeAlertsObserver()
        alertsChannel?.setStreamHandler(null)
        alertsChannel = null
    }
}

data class ServiceEvent(val status: Status, val alert: Alert? = null, val message: String? = null)
