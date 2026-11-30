package com.oriolgomez.ecobox

import android.app.Application

class EcoboxApp : Application() {
    override fun onCreate() {
        super.onCreate()
        ServiceLocator.init(this)
    }
}
