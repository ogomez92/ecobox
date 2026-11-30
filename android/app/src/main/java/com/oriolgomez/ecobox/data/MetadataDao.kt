package com.oriolgomez.ecobox.data

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query

@Dao
interface MetadataDao {
    @Query("SELECT * FROM metadata WHERE path = :path LIMIT 1")
    suspend fun get(path: String): MetadataEntity?

    @Query("SELECT * FROM metadata")
    suspend fun getAll(): List<MetadataEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(entity: MetadataEntity)

    @Query("DELETE FROM metadata WHERE path = :path")
    suspend fun delete(path: String)

    @Query("SELECT * FROM chaptered_metadata WHERE folderPath = :folderPath LIMIT 1")
    suspend fun getChaptered(folderPath: String): ChapteredMetadataEntity?

    @Query("SELECT * FROM chaptered_metadata")
    suspend fun getAllChaptered(): List<ChapteredMetadataEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertChaptered(entity: ChapteredMetadataEntity)

    @Query("DELETE FROM chaptered_metadata WHERE folderPath = :folderPath")
    suspend fun deleteChaptered(folderPath: String)

    @Query("SELECT * FROM book_metadata WHERE folderPath = :folderPath LIMIT 1")
    suspend fun getBook(folderPath: String): BookMetadataEntity?

    @Query("SELECT * FROM book_metadata")
    suspend fun getAllBooks(): List<BookMetadataEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertBook(entity: BookMetadataEntity)

    @Query("DELETE FROM book_metadata WHERE folderPath = :folderPath")
    suspend fun deleteBook(folderPath: String)
}
