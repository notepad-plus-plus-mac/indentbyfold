/*
 * IndentByFold plugin for Notepad++ macOS
 * Ported from Windows IndentByFold by Ben Bluemel, Frank Fesevur
 *
 * Features:
 *   - Auto-indent lines based on Scintilla fold levels
 *   - Reindent entire file command
 *   - Smart indent on newline: inherits parent fold indent
 *   - Handles fold level changes for de-denting closing constructs
 *   - Language-aware: special handling for Ruby, HTML, Lisp, Lua, Pascal, XML
 *
 * License: GPLv2+
 */

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"
#import <Cocoa/Cocoa.h>
#include <cstring>
#include <string>

// ── Plugin state ────────────────────────────────────────────────────────

static const char *PLUGIN_NAME = "Indent By Fold";
static const int NB_FUNC = 5;
static FuncItem funcItem[NB_FUNC];
static NppData nppData;

// Language type constants (matching Windows Notepad++ L_* enum)
enum LangType {
    L_TEXT = 0, L_PHP = 1, L_C = 2, L_CPP = 3, L_CS = 4, L_OBJC = 5,
    L_JAVA = 6, L_RC = 7, L_HTML = 8, L_XML = 9, L_MAKEFILE = 10,
    L_PASCAL = 11, L_BATCH = 12, L_INI = 13, L_ASCII = 14, L_USER = 15,
    L_ASP = 16, L_SQL = 17, L_VB = 18, L_JS = 19, L_CSS = 20,
    L_PERL = 21, L_PYTHON = 22, L_LUA = 23, L_TEX = 24, L_FORTRAN = 25,
    L_BASH = 26, L_FLASH = 27, L_NSIS = 28, L_TCL = 29, L_LISP = 30,
    L_SCHEME = 31, L_ASM = 32, L_DIFF = 33, L_PROPS = 34, L_PS = 35,
    L_RUBY = 36
};

// Internal state for tracking fold changes and auto-indent
static bool decrementAfterAutoC = false;
static bool decrementAfterPaint = false;
static int linetodecrement = 0;
static int indentationtouse = 0;
static int foldleveltomatch = 0;
static int postoblame = 0;
static LangType langType = L_TEXT;
static bool isNewLine = false;
static int newLine = -1;
static int lastFoldDownLine = -1;
static int toggleDownUpLine = -1;
static bool useNextLine = false;

// ── Forward declarations ────────────────────────────────────────────────

static void reindentFile();
static void openOnlineManual();
static void aboutDlg();

// ── Helpers ─────────────────────────────────────────────────────────────

static NppHandle getCurScintilla()
{
    int which = -1;
    nppData._sendMessage(nppData._nppHandle, NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    if (which == -1)
        return 0;
    return (which == 0) ? nppData._scintillaMainHandle : nppData._scintillaSecondHandle;
}

static intptr_t sci(NppHandle h, uint32_t msg, uintptr_t w = 0, intptr_t l = 0)
{
    return nppData._sendMessage(h, msg, w, l);
}

static intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0)
{
    return nppData._sendMessage(nppData._nppHandle, msg, w, l);
}

// ── Indent logic ────────────────────────────────────────────────────────

static void indentLine(NppHandle h, int line, bool doingwholefile)
{
    int tabWidth = (int)sci(h, SCI_GETTABWIDTH);
    int foldparentline = (int)sci(h, SCI_GETFOLDPARENT, (uintptr_t)line);
    int foldlevellastline = (int)sci(h, SCI_GETFOLDLEVEL, (uintptr_t)(line - 1));
    int foldlevellast = foldlevellastline & SC_FOLDLEVELNUMBERMASK;
    int foldlevelcurline = (int)sci(h, SCI_GETFOLDLEVEL, (uintptr_t)line);
    int foldlevel = foldlevelcurline & SC_FOLDLEVELNUMBERMASK;

    bool islastlinefoldparent = (foldlevellastline & SC_FOLDLEVELHEADERFLAG) ? true : false;
    int lastlinelength = (int)sci(h, SCI_GETLINEENDPOSITION, (uintptr_t)(line - 1))
                       - (int)sci(h, SCI_POSITIONFROMLINE, (uintptr_t)(line - 1));
    int lastlineindent = (int)sci(h, SCI_GETLINEINDENTATION, (uintptr_t)(line - 1)) / tabWidth;

    if (!islastlinefoldparent && toggleDownUpLine == line - 1) {
        islastlinefoldparent = true;
    }

    // If the Fold Parent is the line above the new line then we indent
    if (islastlinefoldparent && foldparentline != line && lastlinelength > lastlineindent) {
        int indent = (int)sci(h, SCI_GETLINEINDENTATION, (uintptr_t)foldparentline);
        sci(h, SCI_SETLINEINDENTATION, (uintptr_t)line, (intptr_t)(indent + tabWidth));
    } else if (doingwholefile && foldlevellast > foldlevel) {
        foldparentline = (int)sci(h, SCI_GETFOLDPARENT, (uintptr_t)(line - 1));
        int indent = (int)sci(h, SCI_GETLINEINDENTATION, (uintptr_t)foldparentline);
        sci(h, SCI_SETLINEINDENTATION, (uintptr_t)(line - 1), (intptr_t)indent);
        sci(h, SCI_SETLINEINDENTATION, (uintptr_t)line, (intptr_t)indent);
    } else {
        int indent = (int)sci(h, SCI_GETLINEINDENTATION, (uintptr_t)(line - 1));
        sci(h, SCI_SETLINEINDENTATION, (uintptr_t)line, (intptr_t)indent);
    }
}

static void onSciCharAdded(int ch)
{
    NppHandle h = getCurScintilla();
    if (!h) return;

    int currentpos = (int)sci(h, SCI_GETCURRENTPOS);
    int line = (int)sci(h, SCI_LINEFROMPOSITION, (uintptr_t)currentpos);
    int eol = (int)sci(h, SCI_GETEOLMODE);

    if (ch == '\n' || (eol == SC_EOL_CR && ch == '\r')) {
        indentLine(h, line, false);
        isNewLine = true;
        newLine = line;
        int indentpos = (int)sci(h, SCI_GETLINEINDENTPOSITION, (uintptr_t)line);
        sci(h, SCI_GOTOPOS, (uintptr_t)indentpos);
    } else {
        isNewLine = false;
        newLine = -1;
    }
}

static void onLangChanged()
{
    int lt = 0;
    npp(NPPM_GETCURRENTLANGTYPE, 0, (intptr_t)&lt);
    langType = (LangType)lt;
    useNextLine = (langType == L_RUBY || langType == L_HTML || langType == L_LISP
                || langType == L_LUA  || langType == L_PASCAL || langType == L_XML);
}

// ── Commands ────────────────────────────────────────────────────────────

static void reindentFile()
{
    // Python uses significant whitespace - skip
    if (langType == L_PYTHON)
        return;

    @autoreleasepool {
        [[NSCursor arrowCursor] push]; // wait cursor not applicable on macOS the same way
    }

    NppHandle h = getCurScintilla();
    if (!h) return;

    sci(h, SCI_BEGINUNDOACTION);
    int linecount = (int)sci(h, SCI_GETLINECOUNT);
    sci(h, SCI_SETLINEINDENTATION, 0, 0);
    for (int line = 1; line <= linecount; line++) {
        indentLine(h, line, true);
    }
    sci(h, SCI_ENDUNDOACTION);

    @autoreleasepool {
        [NSCursor pop];
    }
}

static void openOnlineManual()
{
    @autoreleasepool {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://indentbyfold.readthedocs.io"]];
    }
}

static void aboutDlg()
{
    @autoreleasepool {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"About IndentByFold";
        alert.informativeText =
            @"IndentByFold by Ben Bluemel, Frank Fesevur\n\n"
            @"https://github.com/ffes/indentbyfold/\n\n"
            @"macOS port";
        // Default app icon is used — the hardcoded logo100px.png path the
        // original port tried to load doesn't exist in any known host layout.
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
    }
}

// ── Plugin exports ──────────────────────────────────────────────────────

extern "C" NPP_EXPORT void setInfo(NppData data)
{
    nppData = data;

    lastFoldDownLine = -1;
    toggleDownUpLine = -1;
    newLine = -1;
    isNewLine = false;
    decrementAfterAutoC = false;
    decrementAfterPaint = false;
    postoblame = 0;
    langType = L_TEXT;

    strlcpy(funcItem[0]._itemName, "Reindent File", NPP_MENU_ITEM_SIZE);
    funcItem[0]._pFunc = reindentFile;
    funcItem[0]._init2Check = false;
    funcItem[0]._pShKey = nullptr;

    // Separator
    strlcpy(funcItem[1]._itemName, "-", NPP_MENU_ITEM_SIZE);
    funcItem[1]._pFunc = nullptr;
    funcItem[1]._init2Check = false;
    funcItem[1]._pShKey = nullptr;

    strlcpy(funcItem[2]._itemName, "Open Online Manual", NPP_MENU_ITEM_SIZE);
    funcItem[2]._pFunc = openOnlineManual;
    funcItem[2]._init2Check = false;
    funcItem[2]._pShKey = nullptr;

    // Separator
    strlcpy(funcItem[3]._itemName, "-", NPP_MENU_ITEM_SIZE);
    funcItem[3]._pFunc = nullptr;
    funcItem[3]._init2Check = false;
    funcItem[3]._pShKey = nullptr;

    strlcpy(funcItem[4]._itemName, "About...", NPP_MENU_ITEM_SIZE);
    funcItem[4]._pFunc = aboutDlg;
    funcItem[4]._init2Check = false;
    funcItem[4]._pShKey = nullptr;
}

extern "C" NPP_EXPORT const char *getName()
{
    return PLUGIN_NAME;
}

extern "C" NPP_EXPORT FuncItem *getFuncsArray(int *nbF)
{
    *nbF = NB_FUNC;
    return funcItem;
}

extern "C" NPP_EXPORT void beNotified(SCNotification *notifyCode)
{
    uintptr_t nppHandle = nppData._nppHandle;

    if (notifyCode->nmhdr.hwndFrom == (void *)(uintptr_t)nppHandle) {
        // Notifications from Notepad++
        switch (notifyCode->nmhdr.code) {
            case NPPN_BUFFERACTIVATED:
            case NPPN_FILESAVED:
            case NPPN_LANGCHANGED:
                onLangChanged();
                break;
            case NPPN_READY:
                break;
            case NPPN_SHUTDOWN:
                break;
            default:
                break;
        }
    } else {
        // Notifications from Scintilla
        NppHandle h = getCurScintilla();
        switch (notifyCode->nmhdr.code) {
            case SCN_CHARADDED:
                onSciCharAdded(notifyCode->ch);
                break;

            case SCN_AUTOCSELECTION:
            case SCN_PAINTED:
            case SCN_AUTOCCANCELLED: {
                bool autocselection = (notifyCode->nmhdr.code == SCN_AUTOCSELECTION);
                if ((notifyCode->nmhdr.code != SCN_PAINTED && decrementAfterAutoC)
                    || (notifyCode->nmhdr.code == SCN_PAINTED && decrementAfterPaint))
                {
                    if (decrementAfterPaint) decrementAfterPaint = false;
                    else decrementAfterAutoC = false;

                    if (!h) break;
                    int curpos = (int)sci(h, SCI_GETCURRENTPOS);
                    int curline = (int)sci(h, SCI_LINEFROMPOSITION, (uintptr_t)curpos);
                    int curFold = (int)sci(h, SCI_GETFOLDLEVEL, (uintptr_t)(curline + 1));

                    if (postoblame == curpos
                        && (curFold == foldleveltomatch || notifyCode->nmhdr.code == SCN_PAINTED))
                    {
                        if (autocselection
                            && postoblame == (int)(notifyCode->position + (int)strlen(notifyCode->text)))
                        {
                            sci(h, SCI_AUTOCCANCEL);
                            sci(h, SCI_SETLINEINDENTATION, (uintptr_t)curline, (intptr_t)indentationtouse);
                            lastFoldDownLine = curline;
                        } else if (!autocselection) {
                            sci(h, SCI_SETLINEINDENTATION, (uintptr_t)curline, (intptr_t)indentationtouse);
                            lastFoldDownLine = curline;
                        }
                    }
                }
                break;
            }

            case SCN_MODIFIED: {
                if (!(notifyCode->modificationType & SC_MOD_CHANGEFOLD))
                    break;
                if (!h) break;

                int foldlevelNowMask = notifyCode->foldLevelNow;
                bool foldlevelnowishead = false;
                if (foldlevelNowMask & SC_FOLDLEVELWHITEFLAG)
                    foldlevelNowMask &= ~SC_FOLDLEVELWHITEFLAG;
                if (foldlevelNowMask & SC_FOLDLEVELHEADERFLAG) {
                    foldlevelnowishead = true;
                    foldlevelNowMask &= ~SC_FOLDLEVELHEADERFLAG;
                }
                int foldlevelNowMask2 = foldlevelNowMask & SC_FOLDLEVELNUMBERMASK;

                int foldlevelPrevMask = notifyCode->foldLevelPrev;
                if (foldlevelPrevMask & SC_FOLDLEVELWHITEFLAG)
                    foldlevelPrevMask &= ~SC_FOLDLEVELWHITEFLAG;
                if (foldlevelPrevMask & SC_FOLDLEVELHEADERFLAG)
                    foldlevelPrevMask &= ~SC_FOLDLEVELHEADERFLAG;
                int foldlevelPrevMask2 = foldlevelPrevMask & SC_FOLDLEVELNUMBERMASK;

                bool shifted = false;
                if (foldlevelNowMask2 == foldlevelPrevMask2 && foldlevelNowMask != foldlevelPrevMask) {
                    shifted = true;
                    foldlevelNowMask = (notifyCode->foldLevelNow >> 16);
                    foldlevelPrevMask = (notifyCode->foldLevelPrev >> 16);
                } else {
                    foldlevelNowMask = foldlevelNowMask2;
                    foldlevelPrevMask = foldlevelPrevMask2;
                }

                if (foldlevelNowMask < foldlevelPrevMask) {
                    int curline = (int)sci(h, SCI_LINEFROMPOSITION, (uintptr_t)sci(h, SCI_GETCURRENTPOS));
                    if (curline == notifyCode->line
                        || (useNextLine && curline == notifyCode->line - 1))
                    {
                        int actualline = notifyCode->line;
                        if (curline == notifyCode->line - 1)
                            actualline--;

                        int foldparentline = (int)sci(h, SCI_GETFOLDPARENT, (uintptr_t)actualline);
                        toggleDownUpLine = -1;
                        if (foldlevelnowishead)
                            foldparentline = (int)sci(h, SCI_GETFOLDPARENT, (uintptr_t)(actualline - 1));
                        int foldlevelparent = (int)sci(h, SCI_GETFOLDLEVEL, (uintptr_t)foldparentline);

                        if (shifted)
                            foldlevelparent = foldlevelparent >> 16;
                        else
                            foldlevelparent = foldlevelparent & SC_FOLDLEVELNUMBERMASK;

                        if (foldlevelparent == foldlevelPrevMask
                            || (foldlevelNowMask == foldlevelparent && foldlevelnowishead)
                            || (actualline == notifyCode->line - 1 && foldlevelparent == foldlevelPrevMask - 1))
                        {
                            int indent = (int)sci(h, SCI_GETLINEINDENTATION, (uintptr_t)foldparentline);
                            bool autoCActive = sci(h, SCI_AUTOCACTIVE) != 0;
                            if (autoCActive) {
                                foldleveltomatch = notifyCode->foldLevelNow;
                                decrementAfterAutoC = true;
                                linetodecrement = actualline;
                                postoblame = (int)sci(h, SCI_GETCURRENTPOS);
                                indentationtouse = indent;
                            } else {
                                if (langType == L_HTML) {
                                    decrementAfterPaint = true;
                                    linetodecrement = actualline;
                                    postoblame = (int)sci(h, SCI_GETCURRENTPOS);
                                    indentationtouse = indent;
                                } else {
                                    sci(h, SCI_SETLINEINDENTATION, (uintptr_t)actualline, (intptr_t)indent);
                                    lastFoldDownLine = curline;
                                }
                            }
                        }
                    }
                } else if (isNewLine && newLine == notifyCode->line
                           && foldlevelNowMask > foldlevelPrevMask) {
                    isNewLine = false;
                    newLine = -1;
                    indentLine(h, notifyCode->line, false);
                    int indentpos = (int)sci(h, SCI_GETLINEINDENTPOSITION, (uintptr_t)notifyCode->line);
                    sci(h, SCI_GOTOPOS, (uintptr_t)indentpos);
                } else if (!useNextLine && lastFoldDownLine > -1
                           && foldlevelNowMask > foldlevelPrevMask) {
                    int curline = (int)sci(h, SCI_LINEFROMPOSITION, (uintptr_t)sci(h, SCI_GETCURRENTPOS));
                    if (curline == lastFoldDownLine) {
                        toggleDownUpLine = curline;
                    }
                }
                break;
            }

            default:
                break;
        }
    }
}

extern "C" NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t)
{
    return 1;
}
