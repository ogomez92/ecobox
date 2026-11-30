package com.oriolgomez.ecobox.books

/**
 * Lightweight, offline guess of a text's dominant language as a 2-letter code — the
 * stand-in for iOS `NLLanguageRecognizer` when a PDF carries no language metadata.
 * Script detection settles Greek and Cyrillic; Latin-script languages are scored by
 * stop-word frequency over the languages the book-language picker offers.
 */
object LanguageGuesser {

    private val stopWords: Map<String, Set<String>> = mapOf(
        "es" to "de la que el en y los se del las un por con no una su para es al lo como más pero sus le ya o este sí porque esta entre cuando muy sin sobre también me hasta hay donde quien desde todo nos durante todos uno les ni contra otros ese eso ante ellos esto antes algunos qué unos yo otro otras otra él tanto esa estos mucho quienes nada muchos cual poco ella estar estas algunas algo nosotros",
        "en" to "the of and to in a is that for it as was with be by on not he i this are or his from at which but have an they you were her she there one all we their been has would will what if can when who more no out so said up its about into than them only other new some could time these two may then do first any my now such like our over man me even most made after also did many before must through back years where much your way well down should because each just those people how too little state good very make world still own see men work long get here between both life being under never day same another know while last might us great old year off come since against go came right used take three",
        "fr" to "le la les de des du et en un une est que qui dans pour pas sur au avec ce il elle ne se plus par sont ses mais ou comme on aux leur nous vous je tu son sa cette été être fait tout bien même sans aussi deux peu dont ils elles lui moi très faire",
        "pt" to "de a o que e do da em um para é com não uma os no se na por mais as dos como mas foi ao ele das tem à seu sua ou ser quando muito há nos já está eu também só pelo pela até isso ela entre era depois sem mesmo aos ter seus quem nas me esse eles estão você tinha foram essa num nem suas meu às minha numa pelos elas havia seja qual será nós tenho lhe deles essas esses pelas este fosse dele",
        "it" to "di e il la che è per un in non una sono le del si da con mi ma come io ci questo qui hai lo ha anche della al cosa se nel ho alla dei gli più molto perché ne quando suo sua anche loro essere fatto stato tutto",
        "de" to "der die und in den von zu das mit sich des auf für ist im dem nicht ein eine als auch es an werden aus er hat dass sie nach wird bei einer um am sind noch wie einem über einen so zum war haben nur oder aber vor zur bis mehr durch man sein wurde sei ich",
        "ca" to "de la i el que a en les del per un una amb els no és al es com més dels però hi o seu sa ha són ser sobre també li ja aquest aquesta tot molt quan seva seus fins això",
        "nl" to "de en van het een in is dat op te zijn voor met die niet aan er om ook als dan maar bij of uit nog wel naar door over ze hij was wordt hebben heeft",
        "pl" to "i w na nie się z do to że jest o jak co ale tak po za od tym jego już czy przez dla jej są był być może tylko jako ich mnie by oraz ten jednak"
    ).mapValues { (_, v) -> v.split(' ').toSet() }

    private val tokenRe = Regex("[\\p{L}]+")

    /** Best-guess 2-letter language code, or null when the text gives no signal. */
    fun detect(text: String): String? {
        val sample = text.take(6000)
        var letters = 0
        var greek = 0
        var cyrillic = 0
        for (ch in sample) {
            if (!ch.isLetter()) continue
            letters++
            when (Character.UnicodeBlock.of(ch)) {
                Character.UnicodeBlock.GREEK, Character.UnicodeBlock.GREEK_EXTENDED -> greek++
                Character.UnicodeBlock.CYRILLIC, Character.UnicodeBlock.CYRILLIC_SUPPLEMENTARY -> cyrillic++
                else -> {}
            }
        }
        if (letters == 0) return null
        if (greek * 3 > letters) return "el"
        if (cyrillic * 3 > letters) return "ru"

        val tokens = tokenRe.findAll(sample.lowercase()).map { it.value }.toList()
        if (tokens.isEmpty()) return null
        var best: String? = null
        var bestHits = 0
        for ((lang, words) in stopWords) {
            val hits = tokens.count { it in words }
            if (hits > bestHits) { best = lang; bestHits = hits }
        }
        return if (bestHits >= 3) best else null
    }
}
