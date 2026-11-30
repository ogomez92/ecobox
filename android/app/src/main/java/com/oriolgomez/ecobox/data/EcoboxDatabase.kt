package com.oriolgomez.ecobox.data

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

@Database(
    entities = [MetadataEntity::class, ChapteredMetadataEntity::class, BookMetadataEntity::class],
    version = 2,
    exportSchema = false
)
abstract class EcoboxDatabase : RoomDatabase() {
    abstract fun metadataDao(): MetadataDao

    companion object {
        @Volatile private var instance: EcoboxDatabase? = null

        /** v2 adds TTS book reading state; existing listening history is kept. */
        val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `book_metadata` (" +
                        "`folderPath` TEXT NOT NULL, `currentChunkIndex` INTEGER NOT NULL, " +
                        "`totalChunks` INTEGER NOT NULL, `isFavorite` INTEGER NOT NULL, " +
                        "`updatedAt` INTEGER NOT NULL, `bookmarks` TEXT NOT NULL, " +
                        "PRIMARY KEY(`folderPath`))"
                )
            }
        }

        fun get(context: Context): EcoboxDatabase =
            instance ?: synchronized(this) {
                instance ?: Room.databaseBuilder(
                    context.applicationContext,
                    EcoboxDatabase::class.java,
                    "ecobox.db"
                ).addMigrations(MIGRATION_1_2).fallbackToDestructiveMigration().build().also { instance = it }
            }
    }
}
