/*
 * reloq_synth: one-shot ReLoq C synthesizer for ecobox.
 *
 *   reloq_synth --list                         -> JSON voice catalogue on stdout
 *   echo "text" | reloq_synth [options]        -> 16-bit mono WAV on stdout
 *
 * The ReLoq C engine (https://github.com/hozosch/Reloq-C, GPL-3.0-or-later)
 * is linked in statically, so this one file is the whole engine: no shared
 * library, no language modules, no INI. Every engine setting is a flag; an
 * omitted flag keeps the engine's (or the voice preset's) own default.
 *
 * Exit status: 0 with a WAV (possibly holding no samples, when the text had
 * nothing to pronounce), 2 on a usage error, 1 when the engine failed.
 */
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#endif

#include "reloq_eci.h"

/* ----------------------------------------------------------------------- */
/* Tables (mirroring speechd/reloq.c and nvda/_reloq_languages.py)          */

typedef struct {
    int id;
    const char *locale;
    const char *name;
} Language;

static const Language languages[] = {
    { 0x00010000, "en-US", "American English" },
    { 0x00010001, "en-GB", "British English" },
    { 0x00020000, "es-ES", "Castilian Spanish" },
    { 0x00020001, "es-MX", "Latin American Spanish" },
    { 0x00030000, "fr-FR", "French" },
    { 0x00030001, "fr-CA", "French Canadian" },
    { 0x00040000, "de-DE", "German" },
    { 0x00050000, "it-IT", "Italian" },
    { 0x00060000, "zh-CN", "Mandarin Chinese" },
    { 0x00070000, "pt-BR", "Brazilian Portuguese" },
    { 0x00080000, "ja-JP", "Japanese" },
    { 0x00090000, "fi-FI", "Finnish" },
    { 0x000a0000, "ko-KR", "Korean" },
    { 0x00120000, "el-GR", "Greek" },
    { 0x00130000, "an-ES", "Aragonese" },
};
#define LANGUAGE_COUNT (sizeof languages / sizeof languages[0])

typedef struct {
    const char *name;
    int gender, headSize, pitch, inflection, roughness, breathiness, volume;
} Preset;

static const Preset presets[] = {
    { "Reed",    0, 50, 65, 30,  0,  0, 100 },
    { "Shelly",  1, 50, 81, 30,  0, 50, 100 },
    { "Bobby",   1, 22, 93, 35,  0,  0, 100 },
    { "Rocko",   0, 86, 56, 47,  0,  0, 100 },
    { "Glen",    0, 50, 69, 34,  0,  0, 100 },
    { "Sandy",   1, 56, 89, 35,  0, 40, 100 },
    { "Grandma", 1, 45, 68, 30,  3, 40, 100 },
    { "Grandpa", 0, 30, 61, 44, 18, 20, 100 },
};
#define PRESET_COUNT (sizeof presets / sizeof presets[0])

static const struct { int hertz, code; } sampleRates[] = {
    { 8000, 0 }, { 11025, 1 }, { 16000, 3 }, { 22050, 2 },
    { 32000, 4 }, { 44100, 5 }, { 48000, 6 },
};
#define SAMPLE_RATE_COUNT (sizeof sampleRates / sizeof sampleRates[0])

/* Engine parameters settable by flag: name, ECI parameter, range. Values
 * are passed straight to eciSetParam, so ranges follow reloq_eci.h. */
typedef struct {
    const char *flag;
    int param;
    int low, high;
} ParamFlag;

static const ParamFlag paramFlags[] = {
    /* Voice (applied over the preset). */
    { "--gender",        RELOQ_ECI_GENDER,             0, 1 },
    { "--head-size",     RELOQ_ECI_HEAD_SIZE,          0, 100 },
    { "--pitch",         RELOQ_ECI_NATIVE_PITCH,       0, 100 },
    { "--inflection",    RELOQ_ECI_NATIVE_INFLECTION,  0, 100 },
    { "--roughness",     RELOQ_ECI_ROUGHNESS,          0, 100 },
    { "--breathiness",   RELOQ_ECI_BREATHINESS,        0, 100 },
    { "--volume",        RELOQ_ECI_NATIVE_VOLUME,      0, 100 },
    /* Timing. */
    { "--speed",         RELOQ_ECI_NATIVE_SPEED,       0, 250 },
    { "--wpm",           RELOQ_ECI_NATIVE_WPM,         0, 6000 },
    { "--acoustic-clock", RELOQ_ECI_ORIGINAL_ACOUSTIC_CLOCK, 0, 2 },
    { "--pause-mode",    RELOQ_ECI_PAUSE_MODE,         0, 2 },
    /* Text analysis. */
    { "--abbreviations", -1 /* inverted RELOQ_ECI_DICTIONARY */, 0, 1 },
    { "--phrase-prediction", RELOQ_ECI_PHRASE_PREDICTION, 0, 1 },
    { "--word-segmentation", RELOQ_ECI_WORD_SEGMENTATION, 0, 1 },
    { "--camel-case",    RELOQ_ECI_CAMEL_CASE,         0, 1 },
    { "--camel-ignore-dictionary", RELOQ_ECI_CAMEL_IGNORE_DICTIONARY, 0, 1 },
    { "--process-tags",  RELOQ_ECI_PROCESS_TAGS,       0, 1 },
    /* Intonation. */
    { "--original-questions", RELOQ_ECI_ORIGINAL_QUESTIONS, 0, 1 },
    { "--pitch-declination", RELOQ_ECI_PITCH_DECLINATION, 0, 100 },
    { "--pitch-smoothing", RELOQ_ECI_PITCH_SMOOTHING,  0, 1 },
    { "--pitch-glide-ms", RELOQ_ECI_PITCH_GLIDE_MS,    0, 500 },
    /* Sound. */
    { "--mellow",        RELOQ_ECI_MELLOW_MODE,        0, 1 },
    { "--eq-low",        RELOQ_ECI_EQ_LOW,             0, 24 },
    { "--eq-mid",        RELOQ_ECI_EQ_MID,             0, 24 },
    { "--eq-high",       RELOQ_ECI_EQ_HIGH,            0, 24 },
    /* German /Ej/ glide colour. */
    { "--german-glide-opening",  RELOQ_ECI_GERMAN_GLIDE_OPENING,  0, 100 },
    { "--german-glide-backness", RELOQ_ECI_GERMAN_GLIDE_BACKNESS, 0, 100 },
    { "--german-glide-softness", RELOQ_ECI_GERMAN_GLIDE_SOFTNESS, 0, 100 },
};
#define PARAM_FLAG_COUNT (sizeof paramFlags / sizeof paramFlags[0])

/* ----------------------------------------------------------------------- */
/* Output                                                                   */

static short frame[4096];
static unsigned char *pcm;
static size_t pcmBytes, pcmCapacity;
static int outOfMemory;

static int ECICALL on_message(ECIHand handle, int message, int parameter, void *data)
{
    (void)handle;
    (void)data;
    if (message == RELOQ_ECI_WAVEFORM_BUFFER && parameter > 0) {
        size_t bytes = (size_t)parameter * sizeof(short);
        if (pcmBytes + bytes > pcmCapacity) {
            size_t want = pcmCapacity ? pcmCapacity * 2 : 1 << 20;
            unsigned char *grown;
            while (want < pcmBytes + bytes)
                want *= 2;
            grown = realloc(pcm, want);
            if (!grown) {
                outOfMemory = 1;
                return eciDataAbort;
            }
            pcm = grown;
            pcmCapacity = want;
        }
        memcpy(pcm + pcmBytes, frame, bytes);
        pcmBytes += bytes;
    }
    return eciDataProcessed;
}

static void put_le(unsigned char *p, uint32_t v, int n)
{
    int i;
    for (i = 0; i < n; i++)
        p[i] = (unsigned char)(v >> (8 * i));
}

static int write_wav(int hertz)
{
    unsigned char h[44];
    memcpy(h, "RIFF", 4);
    put_le(h + 4, (uint32_t)(36 + pcmBytes), 4);
    memcpy(h + 8, "WAVEfmt ", 8);
    put_le(h + 16, 16, 4);
    put_le(h + 20, 1, 2);              /* PCM */
    put_le(h + 22, 1, 2);              /* mono */
    put_le(h + 24, (uint32_t)hertz, 4);
    put_le(h + 28, (uint32_t)hertz * 2, 4);
    put_le(h + 32, 2, 2);
    put_le(h + 34, 16, 2);
    memcpy(h + 36, "data", 4);
    put_le(h + 40, (uint32_t)pcmBytes, 4);
    if (fwrite(h, 1, sizeof h, stdout) != sizeof h)
        return -1;
    if (pcmBytes && fwrite(pcm, 1, pcmBytes, stdout) != pcmBytes)
        return -1;
    return fflush(stdout);
}

/* ----------------------------------------------------------------------- */
/* Catalogue                                                                */

static void json_string(const char *s)
{
    putchar('"');
    for (; *s; s++) {
        if (*s == '"' || *s == '\\')
            putchar('\\');
        putchar(*s);
    }
    putchar('"');
}

static int list_voices(void)
{
    size_t l, p;
    int first = 1;
    unsigned int available[64];
    int count = 64;

    if (eciGetAvailableLanguages(available, &count) != 0)
        count = 0;
    putchar('[');
    for (l = 0; l < LANGUAGE_COUNT; l++) {
        int present = 0, i;
        for (i = 0; i < count; i++)
            present |= (int)available[i] == languages[l].id;
        if (count && !present)
            continue;
        for (p = 0; p < PRESET_COUNT; p++) {
            char id[64], name[96];
            snprintf(id, sizeof id, "%s-%s", presets[p].name, languages[l].locale);
            snprintf(name, sizeof name, "%s (%s)", presets[p].name, languages[l].name);
            printf("%s{\"id\":", first ? "" : ",");
            json_string(id);
            printf(",\"name\":");
            json_string(name);
            printf(",\"lang\":");
            json_string(languages[l].locale);
            printf(",\"gender\":\"%s\"}", presets[p].gender ? "female" : "male");
            first = 0;
        }
    }
    puts("]");
    return fflush(stdout) ? 1 : 0;
}

/* ----------------------------------------------------------------------- */
/* Arguments                                                                */

static void usage(void)
{
    size_t i;
    fputs("usage: reloq_synth --list\n"
          "       reloq_synth [--voice-id Preset-xx-YY] [--sample-rate HZ]\n"
          "                   [--pitch-hz HZ] [--dictionary-dir DIR]\n"
          "                   [--eq-filter N,ENABLED,FREQ,GAIN,WIDTH] ...\n", stderr);
    for (i = 0; i < PARAM_FLAG_COUNT; i++)
        fprintf(stderr, "                   [%s %d..%d]\n", paramFlags[i].flag,
                paramFlags[i].low, paramFlags[i].high);
    fputs("Text is read from stdin (UTF-8); a WAV is written to stdout.\n", stderr);
}

static int parse_int(const char *s, long low, long high, long *out)
{
    char *end;
    long v;
    errno = 0;
    v = strtol(s, &end, 10);
    if (errno || end == s || *end || v < low || v > high)
        return 0;
    *out = v;
    return 1;
}

typedef struct {
    int set;
    long value;
} Override;

typedef struct {
    int set;
    long enabled, frequency, gain, width;
} EqFilter;

static int find_voice(const char *id, size_t *language, size_t *preset)
{
    const char *dash = strchr(id, '-');
    size_t l, p, n;
    if (!dash)
        return 0;
    n = (size_t)(dash - id);
    for (p = 0; p < PRESET_COUNT; p++)
        if (strlen(presets[p].name) == n && !strncmp(presets[p].name, id, n))
            break;
    for (l = 0; l < LANGUAGE_COUNT; l++)
        if (!strcmp(languages[l].locale, dash + 1))
            break;
    if (p == PRESET_COUNT || l == LANGUAGE_COUNT)
        return 0;
    *language = l;
    *preset = p;
    return 1;
}

static int set_param(ECIHand h, int param, int value, const char *what)
{
    if (eciSetParam(h, param, value) < 0) {
        fprintf(stderr, "reloq_synth: engine refused %s=%d\n", what, value);
        return 0;
    }
    return 1;
}

static char *read_stdin(size_t *length)
{
    size_t cap = 1 << 16, len = 0, got;
    char *buf = malloc(cap + 1);
    if (!buf)
        return NULL;
    while ((got = fread(buf + len, 1, cap - len, stdin)) > 0) {
        len += got;
        if (len == cap) {
            char *grown;
            if (cap > (size_t)64 << 20) {
                free(buf);
                return NULL;
            }
            grown = realloc(buf, cap * 2 + 1);
            if (!grown) {
                free(buf);
                return NULL;
            }
            buf = grown;
            cap *= 2;
        }
    }
    buf[len] = 0;
    *length = len;
    return buf;
}

int main(int argc, char **argv)
{
    Override overrides[PARAM_FLAG_COUNT];
    EqFilter filters[RELOQ_ECI_EQ_FILTER_COUNT];
    const char *voiceId = "Reed-en-US", *dictionaryDir = NULL;
    long sampleRate = 11025, pitchHz = 0;
    int sampleRateCode = 1;
    size_t language = 0, preset = 0, i, textLength;
    ECIHand h;
    char *text;
    int a, ok;

    memset(overrides, 0, sizeof overrides);
    memset(filters, 0, sizeof filters);
#if defined(_WIN32)
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif

    for (a = 1; a < argc; a++) {
        const char *flag = argv[a];
        const char *value = a + 1 < argc ? argv[a + 1] : NULL;
        if (!strcmp(flag, "--list"))
            return list_voices();
        if (!strcmp(flag, "--help") || !strcmp(flag, "-h")) {
            usage();
            return 0;
        }
        if (!value) {
            fprintf(stderr, "reloq_synth: %s needs a value\n", flag);
            return 2;
        }
        a++;
        if (!strcmp(flag, "--voice-id")) {
            voiceId = value;
            continue;
        }
        if (!strcmp(flag, "--dictionary-dir")) {
            dictionaryDir = *value ? value : NULL;
            continue;
        }
        if (!strcmp(flag, "--sample-rate")) {
            size_t r;
            if (!parse_int(value, 1, 48000, &sampleRate))
                goto bad;
            for (r = 0; r < SAMPLE_RATE_COUNT; r++)
                if (sampleRates[r].hertz == sampleRate)
                    break;
            if (r == SAMPLE_RATE_COUNT)
                goto bad;
            sampleRateCode = sampleRates[r].code;
            continue;
        }
        if (!strcmp(flag, "--pitch-hz")) {
            if (!parse_int(value, 0, 24000, &pitchHz))
                goto bad;
            continue;
        }
        if (!strcmp(flag, "--eq-filter")) {
            long v[5];
            const char *s = value;
            int k;
            for (k = 0; k < 5; k++) {
                char *end;
                errno = 0;
                v[k] = strtol(s, &end, 10);
                if (errno || end == s || (k < 4 ? *end != ',' : *end != 0))
                    goto bad;
                s = end + 1;
            }
            if (v[0] < 0 || v[0] >= RELOQ_ECI_EQ_FILTER_COUNT || v[1] < 0 || v[1] > 1
                || v[2] < 1 || v[2] > 24000 || v[3] < 0 || v[3] > 24
                || v[4] < 10 || v[4] > 400)
                goto bad;
            filters[v[0]].set = 1;
            filters[v[0]].enabled = v[1];
            filters[v[0]].frequency = v[2];
            filters[v[0]].gain = v[3];
            filters[v[0]].width = v[4];
            continue;
        }
        for (i = 0; i < PARAM_FLAG_COUNT; i++)
            if (!strcmp(flag, paramFlags[i].flag))
                break;
        if (i == PARAM_FLAG_COUNT) {
            fprintf(stderr, "reloq_synth: unknown option %s\n", flag);
            usage();
            return 2;
        }
        if (!parse_int(value, paramFlags[i].low, paramFlags[i].high, &overrides[i].value))
            goto bad;
        overrides[i].set = 1;
        continue;
    bad:
        fprintf(stderr, "reloq_synth: invalid value for %s: %s\n", flag, value);
        return 2;
    }

    if (!find_voice(voiceId, &language, &preset)) {
        fprintf(stderr, "reloq_synth: unknown voice %s\n", voiceId);
        return 2;
    }

    text = read_stdin(&textLength);
    if (!text) {
        fputs("reloq_synth: cannot read text\n", stderr);
        return 1;
    }
    /* Nothing to pronounce: a valid, empty WAV (the caller substitutes
     * silence). Whitespace-only text counts as empty. */
    for (i = 0; i < textLength; i++)
        if (text[i] != ' ' && text[i] != '\t' && text[i] != '\r' && text[i] != '\n')
            break;
    if (i == textLength)
        return write_wav((int)sampleRate) ? 1 : 0;

    h = eciNewEx(languages[language].id);
    if (!h) {
        fprintf(stderr, "reloq_synth: engine could not open %s\n", languages[language].locale);
        return 1;
    }
    eciRegisterCallback(h, on_message, NULL);
    ok = eciSetOutputBuffer(h, (int)(sizeof frame / sizeof frame[0]), frame) > 0
        && set_param(h, RELOQ_ECI_VOICE_MODE, RELOQ_ECI_VOICE_GENERIC, "voice mode")
        && set_param(h, RELOQ_ECI_SAMPLE_RATE, sampleRateCode, "sample rate")
        && set_param(h, RELOQ_ECI_GENDER, presets[preset].gender, "gender")
        && set_param(h, RELOQ_ECI_HEAD_SIZE, presets[preset].headSize, "head size")
        && set_param(h, RELOQ_ECI_ROUGHNESS, presets[preset].roughness, "roughness")
        && set_param(h, RELOQ_ECI_BREATHINESS, presets[preset].breathiness, "breathiness")
        && set_param(h, RELOQ_ECI_NATIVE_PITCH, presets[preset].pitch, "pitch")
        && set_param(h, RELOQ_ECI_NATIVE_INFLECTION, presets[preset].inflection, "inflection")
        && set_param(h, RELOQ_ECI_NATIVE_VOLUME, presets[preset].volume, "volume");
    for (i = 0; ok && i < PARAM_FLAG_COUNT; i++) {
        if (!overrides[i].set)
            continue;
        if (paramFlags[i].param < 0) /* --abbreviations: ECI polarity is inverted */
            ok = set_param(h, RELOQ_ECI_DICTIONARY, overrides[i].value ? 0 : 1, "abbreviations");
        else
            ok = set_param(h, paramFlags[i].param, (int)overrides[i].value, paramFlags[i].flag + 2);
    }
    for (i = 0; ok && i < RELOQ_ECI_EQ_FILTER_COUNT; i++) {
        int base = RELOQ_ECI_EQ_FILTER_BASE + (int)i * RELOQ_ECI_EQ_FILTER_STRIDE;
        if (!filters[i].set)
            continue;
        ok = set_param(h, base + 1, (int)filters[i].frequency, "eq filter frequency")
            && set_param(h, base + 2, (int)filters[i].gain, "eq filter gain")
            && set_param(h, base + 3, (int)filters[i].width, "eq filter width")
            && set_param(h, base, (int)filters[i].enabled, "eq filter");
    }
    /* Exact base pitch: voice parameter 2 in real-world units (hertz). */
    if (ok && pitchHz > 0) {
        int units = eciGetParam(h, RELOQ_ECI_REAL_WORLD_UNITS);
        ok = units >= 0 && eciSetParam(h, RELOQ_ECI_REAL_WORLD_UNITS, 1) >= 0
            && eciSetVoiceParam(h, 0, eciPitchBaseline, (int)pitchHz) >= 0
            && eciSetParam(h, RELOQ_ECI_REAL_WORLD_UNITS, units) >= 0;
        if (!ok)
            fprintf(stderr, "reloq_synth: engine refused pitch %ld Hz\n", pitchHz);
    }
    if (ok && dictionaryDir && !eciSetDictionaryPath(h, dictionaryDir))
        fprintf(stderr, "reloq_synth: dictionaries in %s could not be loaded; continuing without them\n",
                dictionaryDir);
    if (!ok) {
        eciDelete(h);
        return 1;
    }

    ok = eciAddTextUtf8(h, text, textLength, 0) && eciSynthesize(h) > 0 && eciSynchronize(h);
    if (!ok || outOfMemory) {
        char message[256] = { 0 };
        eciErrorMessage(h, message);
        fprintf(stderr, "reloq_synth: synthesis failed%s%s (stage %d, offset %d)\n",
                message[0] ? ": " : "", message,
                eciGetParam(h, RELOQ_ECI_FAILURE_STAGE),
                eciGetParam(h, RELOQ_ECI_FAILURE_UTF8_OFFSET));
        eciDelete(h);
        return 1;
    }
    eciDelete(h);
    free(text);
    return write_wav((int)sampleRate) ? 1 : 0;
}
