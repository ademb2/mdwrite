#pragma once

#include <QColor>
#include <QFont>
#include <QQuickPaintedItem>
#include <QTextCursor>
#include <QTextDocument>
#include <QUrl>

void registerMdwriteTypes();

// Paints a Markdown document as rendered rich text: real headings, bold and
// italic, tables with borders, lists, quotes and images. It draws only the
// visible part of the document, so the editor's own Flickable can scroll it
// without allocating a texture the height of the whole document.
class MarkdownView : public QQuickPaintedItem {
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

    qreal columnWidth() const { return m_columnWidth; }
    void setColumnWidth(qreal width);
    qreal topMargin() const { return m_topMargin; }
    void setTopMargin(qreal margin);
    qreal contentHeight() const { return m_contentHeight; }
    qreal scrollY() const { return m_scrollY; }
    void setScrollY(qreal y);

    bool hasSelection() const { return m_selectionCursor.hasSelection(); }

    // Selection is driven from QML's mouse area and shortcuts. Coordinates
    // are in this item's space; the view maps them into the document, which
    // accounts for the centered column and the current scroll offset.
    Q_INVOKABLE void beginSelection(qreal x, qreal y);
    Q_INVOKABLE void extendSelection(qreal x, qreal y);
    Q_INVOKABLE void selectWord(qreal x, qreal y);
    Q_INVOKABLE void selectAll();
    Q_INVOKABLE void clearSelection();
    Q_INVOKABLE void copySelection();

    void paint(QPainter *painter) override;

signals:
    void textChanged();
    void baseUrlChanged();
    void fontChanged();
    void colorsChanged();
    void columnWidthChanged();
    void topMarginChanged();
    void contentHeightChanged();
    void scrollYChanged();
    void selectionChanged();

protected:
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;

private:
    QFont documentFont() const;
    int positionAt(qreal x, qreal y) const;
    void rebuild();
    void styleDocument();

    QString m_text;
    QUrl m_baseUrl;
    QString m_fontFamily = QStringLiteral("IBM Plex Mono");
    int m_fontPixelSize = 20;
    QColor m_textColor = QColor(Qt::black);
    QColor m_backgroundColor = QColor(Qt::white);
    QColor m_accentColor;
    QColor m_borderColor;
    QColor m_headerColor;
    qreal m_columnWidth = 640;
    qreal m_topMargin = 42;
    qreal m_contentHeight = 0;
    qreal m_scrollY = 0;
    QTextDocument m_document;
    QTextCursor m_selectionCursor;
    int m_selectionAnchor = 0;
    bool m_rebuilding = false;
};
