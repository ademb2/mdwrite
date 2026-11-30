#include "markdownview.h"

#include <QAbstractTextDocumentLayout>
#include <QFont>
#include <QPainter>
#include <QPalette>
#include <QTextBlock>
#include <QTextBlockFormat>
#include <QTextCursor>
#include <QTextFrame>
#include <QTextTable>
#include <QtQml>

void registerMdwriteTypes() {
    qmlRegisterType<MarkdownView>("Mdwrite", 1, 0, "MarkdownView");
}

namespace {

QColor blend(const QColor &from, const QColor &to, qreal amount) {
    return QColor::fromRgbF(from.redF() + (to.redF() - from.redF()) * amount,
                            from.greenF() + (to.greenF() - from.greenF()) * amount,
                            from.blueF() + (to.blueF() - from.blueF()) * amount);
}

void appendTables(QTextFrame *frame, QList<QTextTable *> &tables) {
    for (auto it = frame->begin(); it != frame->end(); ++it) {
        QTextFrame *child = it.currentFrame();
        if (!child)
            continue;
        if (auto *table = dynamic_cast<QTextTable *>(child))
            tables.append(table);
        appendTables(child, tables);
    }
}

} // namespace

MarkdownView::MarkdownView(QQuickItem *parent)
    : QQuickPaintedItem(parent) {
    setAntialiasing(true);
    setOpaquePainting(false);
}

void MarkdownView::setText(const QString &text) {
    if (m_text == text)
        return;

    m_text = text;
    rebuild();
    emit textChanged();
}

void MarkdownView::setBaseUrl(const QUrl &url) {
    if (m_baseUrl == url)
        return;

    m_baseUrl = url;
    rebuild();
    emit baseUrlChanged();
}

void MarkdownView::setFontFamily(const QString &family) {
    if (m_fontFamily == family)
        return;

    m_fontFamily = family;
    rebuild();
    emit fontChanged();
}

void MarkdownView::setFontPixelSize(int size) {
    size = qMax(1, size);
    if (m_fontPixelSize == size)
        return;

    m_fontPixelSize = size;
    rebuild();
    emit fontChanged();
}

void MarkdownView::setTextColor(const QColor &color) {
    if (m_textColor == color)
        return;

    m_textColor = color;
    rebuild();
    emit colorsChanged();
}

void MarkdownView::setBackgroundColor(const QColor &color) {
    if (m_backgroundColor == color)
        return;

    m_backgroundColor = color;
    rebuild();
    emit colorsChanged();
}

void MarkdownView::setAccentColor(const QColor &color) {
    if (m_accentColor == color)
        return;

    m_accentColor = color;
    rebuild();
    emit colorsChanged();
}

void MarkdownView::setBorderColor(const QColor &color) {
    if (m_borderColor == color)
        return;

    m_borderColor = color;
    rebuild();
    emit colorsChanged();
}

void MarkdownView::setHeaderColor(const QColor &color) {
    if (m_headerColor == color)
        return;

    m_headerColor = color;
    rebuild();
    emit colorsChanged();
}

void MarkdownView::setColumnWidth(qreal width) {
    width = qMax<qreal>(1, width);
    if (qFuzzyCompare(m_columnWidth, width))
        return;

    m_columnWidth = width;
    rebuild();
    emit columnWidthChanged();
}

void MarkdownView::setTopMargin(qreal margin) {
    margin = qMax<qreal>(0, margin);
    if (qFuzzyCompare(m_topMargin, margin))
        return;

    m_topMargin = margin;
    rebuild();
    emit topMarginChanged();
}

void MarkdownView::setScrollY(qreal y) {
    y = qMax<qreal>(0, y);
    if (qFuzzyCompare(m_scrollY, y))
        return;

    m_scrollY = y;
    update();
    emit scrollYChanged();
}

QFont MarkdownView::documentFont() const {
    QFont font(m_fontFamily);
    font.setPixelSize(m_fontPixelSize);
    return font;
}

void MarkdownView::rebuild() {
    if (m_rebuilding)
        return;

    m_rebuilding = true;
    m_document.setDocumentMargin(0);
    m_document.setDefaultFont(documentFont());
    m_document.setBaseUrl(m_baseUrl);
    m_document.setMarkdown(m_text, QTextDocument::MarkdownDialectGitHub);
    m_document.setTextWidth(qMax<qreal>(1, m_columnWidth));
    styleDocument();
    m_document.setTextWidth(qMax<qreal>(1, m_columnWidth));

    const qreal contentHeight = m_topMargin + m_document.size().height() + 96;
    m_rebuilding = false;

    if (!qFuzzyCompare(contentHeight, m_contentHeight)) {
        m_contentHeight = contentHeight;
        emit contentHeightChanged();
    }
    update();
}

// Qt's Markdown importer makes real QTextTables. Their borders are black by
// default, which vanishes on a dark page, so give them the theme's color and
// shade the header row the way a rendered table expects. The editor's own
// 140% line height carries over to the view so both modes breathe alike.
void MarkdownView::styleDocument() {
    QList<QTextTable *> tables;
    appendTables(m_document.rootFrame(), tables);

    const QColor border = m_borderColor.isValid()
        ? m_borderColor
        : QColor(m_textColor.red(), m_textColor.green(), m_textColor.blue(), 70);
    const QColor header = m_headerColor.isValid()
        ? m_headerColor
        : blend(m_backgroundColor, m_textColor, 0.06);
    const int padding = qBound(4, qRound(m_fontPixelSize * 0.35), 14);
    QColor link = m_accentColor.isValid() ? m_accentColor : m_textColor;
    if (m_backgroundColor.lightnessF() < 0.5 && link.lightnessF() < 0.45)
        link = link.lighter(150);

    for (QTextTable *table : tables) {
        QTextTableFormat format = table->format();
        format.setBorder(1);
        format.setBorderBrush(border);
        format.setBorderStyle(QTextFrameFormat::BorderStyle_Solid);
        format.setCellPadding(padding);
        format.setCellSpacing(0);
        format.setWidth(QTextLength(QTextLength::PercentageLength, 100));
        table->setFormat(format);

        for (int column = 0; column < table->columns(); ++column) {
            QTextTableCell cell = table->cellAt(0, column);
            if (!cell.isValid())
                continue;
            QTextTableCellFormat cellFormat = cell.format().toTableCellFormat();
            cellFormat.setBackground(header);
            cellFormat.setFontWeight(QFont::Bold);
            cell.setFormat(cellFormat);
        }
    }

    for (QTextBlock block = m_document.begin(); block.isValid(); block = block.next()) {
        // Qt's importer gives links a fixed blue; take the theme's color.
        for (auto it = block.begin(); !it.atEnd(); ++it) {
            const QTextFragment fragment = it.fragment();
            if (!fragment.isValid() || !fragment.charFormat().isAnchor())
                continue;
            QTextCursor cursor(block);
            cursor.setPosition(fragment.position());
            cursor.setPosition(fragment.position() + fragment.length(),
                               QTextCursor::KeepAnchor);
            QTextCharFormat format;
            format.setForeground(link);
            format.setFontUnderline(true);
            cursor.mergeCharFormat(format);
        }

        QTextBlockFormat format = block.blockFormat();
        if (qFuzzyCompare(format.lineHeight(), qreal(140))
                && format.lineHeightType() == QTextBlockFormat::ProportionalHeight)
            continue;
        format.setLineHeight(140, QTextBlockFormat::ProportionalHeight);
        QTextCursor cursor(block);
        cursor.setBlockFormat(format);
    }
}

void MarkdownView::paint(QPainter *painter) {
    if (m_text.isEmpty())
        return;

    painter->setRenderHint(QPainter::Antialiasing, true);
    painter->setRenderHint(QPainter::TextAntialiasing, true);
    painter->save();
    painter->translate(qMax<qreal>(0, (width() - m_columnWidth) / 2.0),
                       m_topMargin - m_scrollY);

    QAbstractTextDocumentLayout::PaintContext context;
    context.palette.setColor(QPalette::Text, m_textColor);
    QColor link = m_accentColor.isValid() ? m_accentColor : m_textColor;
    // A dark accent on a dark page is unreadable; lift it while keeping the
    // theme's hue.
    if (m_backgroundColor.lightnessF() < 0.5 && link.lightnessF() < 0.45)
        link = link.lighter(150);
    context.palette.setColor(QPalette::Link, link);
    context.palette.setColor(QPalette::LinkVisited, link);
    // In document coordinates, the part of the page the viewport shows.
    context.clip = QRectF(0, m_scrollY - m_topMargin, m_columnWidth, height());
    m_document.documentLayout()->draw(painter, context);
    painter->restore();
}

void MarkdownView::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) {
    QQuickPaintedItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size())
        update();
}
