#pragma once

#include <QColor>
#include <QFont>
#include <QHash>
#include <QImage>
#include <QQuickItem>
#include <QSizeF>
#include <QTextCursor>
#include <QTextDocument>
#include <QUrl>

void registerMdwriteTypes();

class QSGNode;

// Paints a Markdown document as rendered rich text: real headings, bold and
// italic, tables with borders, lists, quotes and images. It draws only the
// visible part of the document, so the editor's own Flickable can scroll it
// without allocating a texture the height of the whole document.
class MarkdownView : public QQuickItem {
    Q_OBJECT
    Q_PROPERTY(QString text READ text WRITE setText NOTIFY textChanged)
    Q_PROPERTY(QUrl baseUrl READ baseUrl WRITE setBaseUrl NOTIFY baseUrlChanged)
    Q_PROPERTY(QString fontFamily READ fontFamily WRITE setFontFamily NOTIFY fontChanged)
    Q_PROPERTY(int fontPixelSize READ fontPixelSize WRITE setFontPixelSize NOTIFY fontChanged)
    Q_PROPERTY(QColor textColor READ textColor WRITE setTextColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor backgroundColor READ backgroundColor WRITE setBackgroundColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor accentColor READ accentColor WRITE setAccentColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor borderColor READ borderColor WRITE setBorderColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor headerColor READ headerColor WRITE setHeaderColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor selectionColor READ selectionColor WRITE setSelectionColor
                   NOTIFY selectionColorsChanged)
    Q_PROPERTY(QColor selectionTextColor READ selectionTextColor WRITE setSelectionTextColor
                   NOTIFY selectionColorsChanged)
    Q_PROPERTY(qreal columnWidth READ columnWidth WRITE setColumnWidth NOTIFY columnWidthChanged)
    Q_PROPERTY(qreal topMargin READ topMargin WRITE setTopMargin NOTIFY topMarginChanged)
    Q_PROPERTY(qreal contentHeight READ contentHeight NOTIFY contentHeightChanged)
    Q_PROPERTY(qreal scrollY READ scrollY WRITE setScrollY NOTIFY scrollYChanged)
    Q_PROPERTY(bool hasSelection READ hasSelection NOTIFY selectionChanged)

public:
    explicit MarkdownView(QQuickItem *parent = nullptr);

    QString text() const { return m_text; }
    void setText(const QString &text);

    QUrl baseUrl() const { return m_baseUrl; }
    void setBaseUrl(const QUrl &url);

    QString fontFamily() const { return m_fontFamily; }
    void setFontFamily(const QString &family);
    int fontPixelSize() const { return m_fontPixelSize; }
    void setFontPixelSize(int size);

    QColor textColor() const { return m_textColor; }
    void setTextColor(const QColor &color);
    QColor backgroundColor() const { return m_backgroundColor; }
    void setBackgroundColor(const QColor &color);
    QColor accentColor() const { return m_accentColor; }
    void setAccentColor(const QColor &color);
    QColor borderColor() const { return m_borderColor; }
    void setBorderColor(const QColor &color);
    QColor headerColor() const { return m_headerColor; }
    void setHeaderColor(const QColor &color);
    QColor selectionColor() const { return m_selectionColor; }
    void setSelectionColor(const QColor &color);
    QColor selectionTextColor() const { return m_selectionTextColor; }
    void setSelectionTextColor(const QColor &color);

    qreal columnWidth() const { return m_columnWidth; }
    void setColumnWidth(qreal width);
    qreal topMargin() const { return m_topMargin; }
    void setTopMargin(qreal margin);
    qreal contentHeight() const {
        const bool wasReading = m_readingContentHeight;
        m_readingContentHeight = true;
        ensureUpToDate();
        m_readingContentHeight = wasReading;
        return m_contentHeight;
    }
    qreal scrollY() const { return m_scrollY; }
    void setScrollY(qreal y);

    bool hasSelection() const {
        ensureUpToDate();
        return m_selectionCursor.hasSelection();
    }

    // Selection is driven from QML's mouse area and shortcuts. Coordinates
    // are in this item's space; the view maps them into the document, which
    // accounts for the centered column and the current scroll offset.
    Q_INVOKABLE void beginSelection(qreal x, qreal y, int clickCount = 1);
    Q_INVOKABLE void extendSelection(qreal x, qreal y);
    Q_INVOKABLE void selectAll();
    Q_INVOKABLE void clearSelection();
    Q_INVOKABLE void copySelection();

    // Links are hovered and opened from QML. linkAt() maps this item's
    // coordinates into the document; openLink() refuses destinations that
    // could run local programs or scripts.
    Q_INVOKABLE QString linkAt(qreal x, qreal y) const;
    Q_INVOKABLE bool openLink(const QString &href) const;

signals:
    void textChanged();
    void baseUrlChanged();
    void fontChanged();
    void colorsChanged();
    void selectionColorsChanged();
    void columnWidthChanged();
    void topMarginChanged();
    void contentHeightChanged();
    void scrollYChanged();
    void selectionChanged();

protected:
    void updatePolish() override;
    QSGNode *updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *data) override;
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    void itemChange(ItemChange change, const ItemChangeData &value) override;

private:
    friend class MdwriteTest;

    // How many times the Markdown has been parsed. Layout, styling and theme
    // changes reuse the parse, so this only moves when the text or its base
    // URL really changes. Tests read it without widening the public API.
    int parseCountForTest() const {
        ensureUpToDate();
        return m_parseCount;
    }

    // Lets tests exercise the scheme policy without asking the desktop to
    // launch a browser or mail client.
    bool isSafeLinkForTest(const QString &href) const;

    QImage frameImageForTest() const { return m_frameImage; }

    QFont documentFont() const;
    QPointF documentPoint(qreal x, qreal y) const;
    int positionAt(qreal x, qreal y) const;
    void scheduleRebuild();
    void flushRebuild();
    void requestRepaint();
    void renderFrame();
    void ensureUpToDate() const;
    void updateContentHeight() const;
    void notifyContentHeightChanged();
    void styleDocument() const;
    void clampImages() const;
    QSizeF naturalImageSize(const QString &name) const;

    QString m_text;
    QUrl m_baseUrl;
    QString m_fontFamily = QStringLiteral("IBM Plex Mono");
    int m_fontPixelSize = 20;
    QColor m_textColor = QColor(Qt::black);
    QColor m_backgroundColor = QColor(Qt::white);
    QColor m_accentColor;
    QColor m_borderColor;
    QColor m_headerColor;
    QColor m_selectionColor;
    QColor m_selectionTextColor;
    qreal m_columnWidth = 640;
    qreal m_topMargin = 42;
    mutable qreal m_contentHeight = 0;
    qreal m_scrollY = 0;
    mutable int m_parseCount = 0;
    mutable QTextDocument m_document;
    mutable QTextCursor m_selectionCursor;
    mutable QHash<QString, QSizeF> m_imageSizes;
    int m_selectionAnchor = 0;
    // Each stage of a rebuild is independent: parsing replaces the document,
    // styling repaints its formats, and layout only changes the width and
    // margins. Coalescing them means a burst of property changes does the
    // least work the final state needs. The flags and document are mutable so
    // const getters can flush the pending rebuild before answering.
    mutable bool m_markdownDirty = false;
    mutable bool m_styleDirty = false;
    mutable bool m_layoutDirty = false;
    bool m_rebuildQueued = false;
    mutable bool m_contentHeightNotifyPending = false;
    mutable bool m_readingContentHeight = false;
    mutable bool m_rebuilding = false;
    QImage m_frameImage;
    bool m_frameDirty = true;
    bool m_textureDirty = false;
    bool m_polishing = false;
};
