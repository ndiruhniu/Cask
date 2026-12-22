#include "ui/MainWindow.h"
#include "ui/PrefixPickerDialog.h"

#include <QApplication>
#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QEvent>
#include <QMessageBox>
#include <QPalette>
#include <QUrl>

#include "core/Config.h"
#include "core/DesktopIntegration.h"
#include "core/I18n.h"

namespace {

// The desktop's platform theme sets the main colours of a dark palette (Window, Base, Text) but may leave the
// roles Fusion uses for bevels and frames (Light, Midlight, Mid, Dark, Shadow) at the light defaults:
// white lines then appear around the menu bar, buttons and lists. They are recomputed from the dark colours.
void fixDarkPalette()
{
    QPalette pal = QApplication::palette();
    if (pal.color(QPalette::Window).lightness() >= 128)
        return;
    const QPalette derived(pal.color(QPalette::Button), pal.color(QPalette::Window));
    bool changed = false;
    for (QPalette::ColorGroup g : {QPalette::Active, QPalette::Inactive, QPalette::Disabled})
        for (QPalette::ColorRole r : {QPalette::Light, QPalette::Midlight, QPalette::Mid, QPalette::Dark, QPalette::Shadow}) {
            if (pal.color(g, r) != derived.color(g, r)) {
                pal.setColor(g, r, derived.color(g, r));
                changed = true;
            }
        }
    if (changed)
        QApplication::setPalette(pal);  // only when something differs, so the palette-change event does not loop
}

// The theme can change while Cask runs (light/dark switch): the fix is applied again.
class PaletteFixer : public QObject
{
public:
    using QObject::QObject;
    bool eventFilter(QObject* obj, QEvent* e) override
    {
        if (e->type() == QEvent::ApplicationPaletteChange && obj == qApp)
            fixDarkPalette();
        return false;
    }
};

}  // namespace

int main(int argc, char* argv[])
{
    // Bundled Qt plugins live in lib/plugins next to the binary, so no qt.conf is needed in the root.
    // They replace the system plugin paths: plugins built for another Qt version are rejected anyway.
    // Must happen before QApplication is created. Uses /proc/self/exe because there is no app object yet.
    const QString exeDir = QFileInfo(QFileInfo(QStringLiteral("/proc/self/exe")).symLinkTarget()).absolutePath();
    if (QFileInfo(exeDir + QStringLiteral("/lib/plugins")).isDir())
        QCoreApplication::setLibraryPaths({exeDir + QStringLiteral("/lib/plugins")});

    // In a Wayland session use Wayland, with X11 (XWayland) as the fallback if the plugin cannot start.
    if (!qEnvironmentVariableIsSet("QT_QPA_PLATFORM") && !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY"))
        qputenv("QT_QPA_PLATFORM", "wayland;xcb");

    QApplication app(argc, argv);
    app.setApplicationName("Cask");
    app.setDesktopFileName(QStringLiteral("cask"));  // the app id on Wayland: matches cask.desktop (icon, grouping)
    app.setApplicationVersion("0.1.0");
    fixDarkPalette();
    app.installEventFilter(new PaletteFixer(&app));

    Config& cfg = Config::instance();
    cfg.ensureLayout();
    I18n::apply(cfg.language());  // by default "system": the language is taken from the system

    // The Cask folder may have been moved: re-check .desktop and mimeinfo.cache; if integration is off, remove the leftovers.
    QString desktopErr;
    if (!DesktopIntegration::sync(cfg.desktopIntegration(), DesktopIntegration::applicationsDir(),
                                  app.applicationFilePath(), &desktopErr))
        qWarning("Desktop integration: %s", qPrintable(desktopErr));

    // Launching a file from the file manager: cask <file>. Show the prefix picker and run it; the main window is not needed.
    QString file;
    for (const QString& a : app.arguments().mid(1)) {
        if (!a.startsWith('-')) {
            file = a.startsWith(QLatin1String("file://")) ? QUrl(a).toLocalFile() : a;
            break;
        }
    }
    if (!file.isEmpty()) {
        const QFileInfo fi(file);
        if (!fi.isFile()) {
            QMessageBox::warning(nullptr, QStringLiteral("Cask"), QObject::tr("File not found: %1").arg(file));
            return 1;
        }
        PrefixManager mgr;
        PrefixPickerDialog picker(&mgr, fi.fileName());
        if (picker.exec() != QDialog::Accepted)
            return 0;
        QString err;
        if (!mgr.launch(picker.prefixName(), PrefixManager::programArgs(fi.absoluteFilePath()), fi.absolutePath(),
                        &err, true)) {
            QMessageBox::warning(nullptr, QStringLiteral("Cask"), err);
            return 1;
        }
        cfg.setLastPrefix(picker.prefixName());
        return 0;
    }

    MainWindow w;
    w.show();

    return app.exec();
}
