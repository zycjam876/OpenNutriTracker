package com.opennutritracker.ont.opennutritracker

import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.MealType
import androidx.health.connect.client.records.NutritionRecord
import androidx.health.connect.client.records.metadata.Metadata
import androidx.health.connect.client.units.Energy
import androidx.health.connect.client.units.Mass
import java.time.Instant
import java.time.ZoneId

/**
 * Writes diary entries to Health Connect as one [NutritionRecord] per food.
 *
 * Every record carries a `clientRecordId` derived from the diary entry's id,
 * so writing the same entry again replaces the earlier record instead of
 * adding a second one (Health Connect upserts on clientRecordId when the
 * clientRecordVersion is not lower than the stored one). That is what makes
 * a re-import, a "send past days" run, or an edit in the diary safe to
 * repeat.
 *
 * The Dart side hands over plain maps (see
 * `lib/core/data/data_source/health/health_connect_nutrition_writer.dart`);
 * every nutrient is a total for the logged amount, already in the unit its
 * key names, and absent keys are simply left off the record.
 */
object HealthConnectNutritionWriter {

    /** Health Connect accepts at most this many records per insert call. */
    private const val BATCH_SIZE = 500

    private val writePermission =
        HealthPermission.getWritePermission(NutritionRecord::class)

    suspend fun hasNutritionWritePermission(context: Context): Boolean {
        val client = HealthConnectClient.getOrCreate(context)
        return client.permissionController.getGrantedPermissions()
            .contains(writePermission)
    }

    /** Inserts or replaces [entries]; returns how many records were sent. */
    suspend fun upsertNutrition(
        context: Context,
        entries: List<Map<String, Any?>>,
    ): Int {
        val client = HealthConnectClient.getOrCreate(context)
        val records = entries.mapNotNull(::toRecord)
        records.chunked(BATCH_SIZE).forEach { client.insertRecords(it) }
        return records.size
    }

    /** Deletes the records this app wrote for the given diary entries. */
    suspend fun deleteNutrition(
        context: Context,
        clientRecordIds: List<String>,
    ) {
        if (clientRecordIds.isEmpty()) return
        val client = HealthConnectClient.getOrCreate(context)
        clientRecordIds.chunked(BATCH_SIZE).forEach { ids ->
            client.deleteRecords(
                recordType = NutritionRecord::class,
                recordIdsList = emptyList(),
                clientRecordIdsList = ids,
            )
        }
    }

    private fun toRecord(entry: Map<String, Any?>): NutritionRecord? {
        val clientRecordId = entry["clientRecordId"] as? String ?: return null
        val startMillis = (entry["startMillis"] as? Number)?.toLong() ?: return null
        val endMillis = (entry["endMillis"] as? Number)?.toLong() ?: return null
        val version = (entry["version"] as? Number)?.toLong()
            ?: System.currentTimeMillis()

        val start = Instant.ofEpochMilli(startMillis)
        val end = Instant.ofEpochMilli(maxOf(endMillis, startMillis + 1))
        val zone = ZoneId.systemDefault().rules

        fun grams(key: String): Mass? = number(entry, key)?.let { Mass.grams(it) }
        fun milligrams(key: String): Mass? =
            number(entry, key)?.let { Mass.milligrams(it) }
        fun micrograms(key: String): Mass? =
            number(entry, key)?.let { Mass.micrograms(it) }

        return NutritionRecord(
            startTime = start,
            startZoneOffset = zone.getOffset(start),
            endTime = end,
            endZoneOffset = zone.getOffset(end),
            name = entry["name"] as? String,
            mealType = mealType(entry["mealType"] as? String),
            energy = number(entry, "energyKcal")?.let { Energy.kilocalories(it) },
            protein = grams("proteinG"),
            totalCarbohydrate = grams("carbsG"),
            totalFat = grams("fatG"),
            sugar = grams("sugarG"),
            dietaryFiber = grams("fiberG"),
            saturatedFat = grams("saturatedFatG"),
            monounsaturatedFat = grams("monounsaturatedFatG"),
            polyunsaturatedFat = grams("polyunsaturatedFatG"),
            transFat = grams("transFatG"),
            cholesterol = milligrams("cholesterolMg"),
            sodium = milligrams("sodiumMg"),
            potassium = milligrams("potassiumMg"),
            magnesium = milligrams("magnesiumMg"),
            calcium = milligrams("calciumMg"),
            iron = milligrams("ironMg"),
            zinc = milligrams("zincMg"),
            phosphorus = milligrams("phosphorusMg"),
            vitaminA = micrograms("vitaminAUg"),
            vitaminC = milligrams("vitaminCMg"),
            vitaminD = micrograms("vitaminDUg"),
            vitaminB6 = milligrams("vitaminB6Mg"),
            vitaminB12 = micrograms("vitaminB12Ug"),
            niacin = milligrams("niacinMg"),
            metadata = Metadata.manualEntry(
                clientRecordId = clientRecordId,
                clientRecordVersion = version,
            ),
        )
    }

    /** A finite, non-negative number, or null — Health Connect rejects the rest. */
    private fun number(entry: Map<String, Any?>, key: String): Double? {
        val value = (entry[key] as? Number)?.toDouble() ?: return null
        return if (value.isFinite() && value >= 0) value else null
    }

    private fun mealType(name: String?): Int = when (name) {
        "breakfast" -> MealType.MEAL_TYPE_BREAKFAST
        "lunch" -> MealType.MEAL_TYPE_LUNCH
        "dinner" -> MealType.MEAL_TYPE_DINNER
        "snack" -> MealType.MEAL_TYPE_SNACK
        else -> MealType.MEAL_TYPE_UNKNOWN
    }
}
