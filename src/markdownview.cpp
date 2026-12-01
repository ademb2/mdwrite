#include "markdownview.h"

#include <QAbstractTextDocumentLayout>
#include <QClipboard>
#include <QDesktopServices>
#include <QFont>
#include <QGuiApplication>
#include <QImage>
#include <QList>
#include <QPainter>
#include <QPalette>
#include <QQuickWindow>
#include <QSGSimpleTextureNode>
#include <QSGTexture>
#include <QTextBlock>
#include <QTextBlockFormat>
#include <QTextCharFormat>
#include <QTextCursor>
#include <QTextDocumentFragment>
#include <QTextFrame>
#include <QTextImageFormat>
#include <QTextTable>
#include <QThread>
#include <QtMath>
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

// Rendered Markdown should never hand a local file or a script to the desktop.
// Web pages and mail are the only destinations a reader can expect to open.
bool isSafeLink(const QUrl &url) {
    if (url.isEmpty() || !url.isValid())
        return false;
    const QString scheme = url.scheme();
    return scheme.compare(QLatin1String("http"), Qt::CaseInsensitive) == 0
        || scheme.compare(QLatin1String("https"), Qt::CaseInsensitive) == 0
        || scheme.compare(QLatin1String("mailto"), Qt::CaseInsensitive) == 0;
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

// A fenced block keeps its BlockCodeFence property even after its
// nonBreakableLines flag is cleared so long lines can wrap. Indented code
// blocks only ever carry the non-breakable flag.
bool isCodeBlock(const QTextBlock &block) {
    const QTextBlockFormat format = block.blockFormat();
    return format.hasProperty(QTextFormat::BlockCodeFence) || format.nonBreakableLines();
}

struct FormatRange {
    int position;
    int length;
    QTextCharFormat format;
};

// Applies each range's format in one edit block, so a burst of inline code or
// image changes relayouts the document once instead of once per range.
void applyCharFormatRanges(QTextDocument &document, const QList<FormatRange> &ranges) {
    if (ranges.isEmpty())
        return;

    QTextCursor edit(&document);
    edit.beginEditBlock();
    for (const FormatRange &range : ranges) {
        QTextCursor cursor(&document);
        cursor.setPosition(range.position);
        cursor.setPosition(range.position + range.length, QTextCursor::KeepAnchor);
        cursor.mergeCharFormat(range.format);
    }
    edit.endEditBlock();
}

} // namespace

MarkdownView::MarkdownView(QQuickItem *parent)
    : QQuickItem(parent) {
    setFlag(ItemHasContents, true);
}

void MarkdownView::setText(const QString &text) {
    if (m_text == text)
        return;

    m_text = text;
    m_markdownDirty = true;
    scheduleRebuild();
    emit textChanged();
}

void MarkdownView::setBaseUrl(const QUrl &url) {
    if (m_baseUrl == url)
        return;

    m_baseUrl = url;
    // Images resolve against the base URL while the Markdown is imported, so
    // a new one needs a fresh parse.
    m_markdownDirty = true;
    scheduleRebuild();
    emit baseUrlChanged();
}

void MarkdownView::setFontFamily(const QString &family) {
    if (m_fontFamily == family)
        return;

    m_fontFamily = family;
    // The Markdown importer chooses heading and code sizes while parsing, so
    // a font change takes another parse to keep them in proportion.
    m_markdownDirty = true;
    scheduleRebuild();
    emit fontChanged();
}

void MarkdownView::setFontPixelSize(int size) {
    size = qMax(1, size);
    if (m_fontPixelSize == size)
        return;

    m_fontPixelSize = size;
    m_markdownDirty = true;
    scheduleRebuild();
    emit fontChanged();
}

void MarkdownView::setTextColor(const QColor &color) {
    if (m_textColor == color)
        return;

    m_textColor = color;
    m_styleDirty = true;
    scheduleRebuild();
    emit colorsChanged();
}

void MarkdownView::setBackgroundColor(const QColor &color) {
    if (m_backgroundColor == color)
        return;

    m_backgroundColor = color;
    m_styleDirty = true;
    scheduleRebuild();
    emit colorsChanged();
}

void MarkdownView::setAccentColor(const QColor &color) {
    if (m_accentColor == color)
        return;

    m_accentColor = color;
    m_styleDirty = true;
    scheduleRebuild();
    emit colorsChanged();
}

void MarkdownView::setBorderColor(const QColor &color) {
    if (m_borderColor == color)
        return;

    m_borderColor = color;
    m_styleDirty = true;
    scheduleRebuild();
    emit colorsChanged();
}

void MarkdownView::setHeaderColor(const QColor &color) {
    if (m_headerColor == color)
        return;

    m_headerColor = color;
    m_styleDirty = true;
    scheduleRebuild();
    emit colorsChanged();
}

void MarkdownView::setSelectionColor(const QColor &color) {
    if (m_selectionColor == color)
        return;

    // The document layout paints the highlight, so only the next frame needs
    // to know about a new selection color.
    m_selectionColor = color;
    requestRepaint();
    emit selectionColorsChanged();
}

void MarkdownView::setSelectionTextColor(const QColor &color) {
    if (m_selectionTextColor == color)
        return;

    m_selectionTextColor = color;
    requestRepaint();
    emit selectionColorsChanged();
}

void MarkdownView::setColumnWidth(qreal width) {
    width = qMax<qreal>(1, width);
    if (qFuzzyCompare(m_columnWidth, width))
        return;

    m_columnWidth = width;
    m_layoutDirty = true;
    scheduleRebuild();
    emit columnWidthChanged();
}

void MarkdownView::setTopMargin(qreal margin) {
    margin = qMax<qreal>(0, margin);
    if (qFuzzyCompare(m_topMargin, margin))
        return;

    m_topMargin = margin;
    // The page height moves with the margin, but the document does not. If a
    // rebuild is already pending, measuring the stale document would publish a
    // height the rebuild immediately replaces; let it compute the height once.
    if (!m_markdownDirty && !m_styleDirty && !m_layoutDirty)
        updateContentHeight();
    requestRepaint();
    emit topMarginChanged();
}

void MarkdownView::setScrollY(qreal y) {
    y = qMax<qreal>(0, y);
    if (qFuzzyCompare(m_scrollY, y))
        return;

    m_scrollY = y;
    requestRepaint();
    emit scrollYChanged();
}

// Maps this item's coordinates into the document: the reading column is
// centered, and the scroll offset moves the document under the viewport.
QPointF MarkdownView::documentPoint(qreal x, qreal y) const {
    const qreal left = qMax<qreal>(0, (width() - m_columnWidth) / 2.0);
    return QPointF(x - left, y - m_topMargin + m_scrollY);
}

// Turns a point in this item into the nearest character position in the
// document. Points outside the text (in a margin, or above/below it) clamp to
// the closest edge, so dragging past the end keeps extending the selection.
int MarkdownView::positionAt(qreal x, qreal y) const {
    ensureUpToDate();
    const qreal documentHeight = qMax<qreal>(1, m_document.size().height());
    QPointF point = documentPoint(x, y);
    point.setX(qBound<qreal>(0, point.x(), qMax<qreal>(0, m_columnWidth - 1)));
    point.setY(qBound<qreal>(0, point.y(), documentHeight - 1));

    int position = m_document.documentLayout()->hitTest(point, Qt::FuzzyHit);
    if (position < 0)
        position = m_document.documentLayout()->hitTest(point, Qt::ExactHit);
    return qBound(0, position, qMax(0, m_document.characterCount() - 1));
}

// Returns the destination under a point in this item, or an empty string when
// the point is outside the reading column or over ordinary text.
QString MarkdownView::linkAt(qreal x, qreal y) const {
    ensureUpToDate();
    const QPointF point = documentPoint(x, y);
    if (point.x() < 0 || point.x() > m_columnWidth || point.y() < 0
            || point.y() > m_document.size().height())
        return QString();
    return m_document.documentLayout()->anchorAt(point);
}

bool MarkdownView::openLink(const QString &href) const {
    const QUrl url(href.trimmed());
    if (!isSafeLink(url))
        return false;
    return QDesktopServices::openUrl(url);
}

bool MarkdownView::isSafeLinkForTest(const QString &href) const {
    return isSafeLink(QUrl(href.trimmed()));
}

void MarkdownView::beginSelection(qreal x, qreal y, int clickCount) {
    ensureUpToDate();
    const int position = positionAt(x, y);
    m_selectionAnchor = position;
    m_selectionCursor = QTextCursor(&m_document);
    m_selectionCursor.setPosition(position);
    if (clickCount == 2) {
        // A double click takes the word under the pointer.
        m_selectionCursor.select(QTextCursor::WordUnderCursor);
    } else if (clickCount >= 3) {
        // A triple click takes the paragraph, as browsers do. In a rendered
        // document that paragraph is the line the reader sees. Moving to the
        // block edges keeps the neighbouring separators out of the copy.
        m_selectionCursor.movePosition(QTextCursor::StartOfBlock);
        m_selectionCursor.movePosition(QTextCursor::EndOfBlock,
                                       QTextCursor::KeepAnchor);
        m_selectionAnchor = m_selectionCursor.anchor();
    }
    requestRepaint();
    emit selectionChanged();
}

void MarkdownView::extendSelection(qreal x, qreal y) {
    ensureUpToDate();
    if (m_selectionCursor.isNull())
        return;

    QTextCursor cursor(&m_document);
    cursor.setPosition(m_selectionAnchor);
    cursor.setPosition(positionAt(x, y), QTextCursor::KeepAnchor);
    m_selectionCursor = cursor;
    requestRepaint();
    emit selectionChanged();
}

void MarkdownView::selectAll() {
    ensureUpToDate();
    m_selectionCursor = QTextCursor(&m_document);
    m_selectionCursor.select(QTextCursor::Document);
    m_selectionAnchor = 0;
    requestRepaint();
    emit selectionChanged();
}

void MarkdownView::clearSelection() {
    ensureUpToDate();
    if (m_selectionCursor.isNull())
        return;

    m_selectionCursor = QTextCursor();
    requestRepaint();
    emit selectionChanged();
}

void MarkdownView::copySelection() {
    ensureUpToDate();
    if (!m_selectionCursor.hasSelection())
        return;

    QGuiApplication::clipboard()->setText(m_selectionCursor.selection().toPlainText());
}

QFont MarkdownView::documentFont() const {
    QFont font(m_fontFamily);
    font.setPixelSize(m_fontPixelSize);
    return font;
}

void MarkdownView::scheduleRebuild() {
    if (m_rebuildQueued)
        return;

    m_rebuildQueued = true;
    QMetaObject::invokeMethod(this, &MarkdownView::flushRebuild, Qt::QueuedConnection);
    requestRepaint();
}

void MarkdownView::flushRebuild() {
    m_rebuildQueued = false;
    ensureUpToDate();
}

void MarkdownView::requestRepaint() {
    m_frameDirty = true;
    if (!m_polishing)
        polish();
}

// Renders the visible part of the document into an image on the GUI thread.
// updatePaintNode() can only upload that image, because the render thread must
// never touch the QTextDocument or its layout.
void MarkdownView::renderFrame() {
    if (QThread::currentThread() != thread()) {
        Q_ASSERT(false);
        return;
    }

    if (m_text.isEmpty() || width() <= 0 || height() <= 0) {
        m_frameImage = QImage();
        return;
    }

    const qreal dpr = window() ? window()->effectiveDevicePixelRatio() : qreal(1.0);
    const QSize pixelSize(qMax(1, qCeil(width() * dpr)),
                          qMax(1, qCeil(height() * dpr)));
    if (m_frameImage.size() != pixelSize
            || m_frameImage.format() != QImage::Format_ARGB32_Premultiplied) {
        m_frameImage = QImage(pixelSize, QImage::Format_ARGB32_Premultiplied);
    }
    m_frameImage.setDevicePixelRatio(dpr);
    m_frameImage.fill(Qt::transparent);

    QPainter painter(&m_frameImage);
    painter.setRenderHint(QPainter::Antialiasing, true);
    painter.setRenderHint(QPainter::TextAntialiasing, true);
    painter.setRenderHint(QPainter::SmoothPixmapTransform, true);
    painter.translate(qMax<qreal>(0, (width() - m_columnWidth) / 2.0),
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
    if (m_selectionCursor.hasSelection()) {
        // The document layout paints selection backgrounds for us. A theme
        // may leave either colour unset, so fall back to the link tint and the
        // page text instead of painting an invalid brush.
        QAbstractTextDocumentLayout::Selection selection;
        selection.cursor = m_selectionCursor;
        QColor highlight = m_selectionColor.isValid() ? m_selectionColor : link;
        if (!m_selectionColor.isValid())
            highlight.setAlphaF(0.3);
        QTextCharFormat format;
        format.setBackground(highlight);
        format.setForeground(m_selectionTextColor.isValid() ? m_selectionTextColor
                                                            : m_textColor);
        selection.format = format;
        context.selections.append(selection);
    }
    // In document coordinates, the part of the page the viewport shows.
    context.clip = QRectF(0, m_scrollY - m_topMargin, m_columnWidth, height());
    m_document.documentLayout()->draw(&painter, context);
}

// Applies every pending stage in dependency order. Property setters only mark
// the stages they affect and queue this, so a burst of changes between frames
// parses and styles the document at most once. Anything that reads the view
// calls this first, keeping the exposed state synchronous for callers and
// tests even before the queued call runs.
void MarkdownView::ensureUpToDate() const {
    if (QThread::currentThread() != thread()) {
        Q_ASSERT(false);
        return;
    }
    if (m_rebuilding || (!m_markdownDirty && !m_styleDirty && !m_layoutDirty))
        return;

    m_rebuilding = true;
    bool selectionCleared = false;

    if (m_markdownDirty) {
        m_markdownDirty = false;
        if (!m_selectionCursor.isNull()) {
            // The document is about to be replaced; old positions no longer
            // mean anything. Announce it once the rebuild is complete so
            // listeners never observe the half-built document.
            m_selectionCursor = QTextCursor();
            selectionCleared = true;
        }
        m_document.setDocumentMargin(0);
        m_document.setDefaultFont(documentFont());
        m_document.setBaseUrl(m_baseUrl);
        m_document.setMarkdown(m_text, QTextDocument::MarkdownDialectGitHub);
        ++m_parseCount;
        m_imageSizes.clear();
        // A new parse starts from the importer's plain formats.
        m_styleDirty = true;
        m_layoutDirty = true;
    }

    if (m_styleDirty) {
        m_styleDirty = false;
        m_document.setDefaultFont(documentFont());
        styleDocument();
        m_layoutDirty = true;
    }

    if (m_layoutDirty) {
        m_layoutDirty = false;
        m_document.setTextWidth(qMax<qreal>(1, m_columnWidth));
        clampImages();
    }

    m_rebuilding = false;
    updateContentHeight();
    MarkdownView *self = const_cast<MarkdownView *>(this);
    self->requestRepaint();
    if (selectionCleared)
        self->selectionChanged();
}

void MarkdownView::updateContentHeight() const {
    const qreal contentHeight = m_topMargin + m_document.size().height() + 96;
    if (qFuzzyCompare(contentHeight, m_contentHeight))
        return;

    m_contentHeight = contentHeight;
    MarkdownView *self = const_cast<MarkdownView *>(this);
    if (!m_readingContentHeight) {
        self->contentHeightChanged();
        return;
    }

    // A getter may be resolving the binding that reads contentHeight, so
    // announcing the change from inside it would look like a binding loop.
    // Deliver the notification after the owning expression has finished.
    if (m_contentHeightNotifyPending)
        return;

    m_contentHeightNotifyPending = true;
    QMetaObject::invokeMethod(self, &MarkdownView::notifyContentHeightChanged,
                              Qt::QueuedConnection);
}

void MarkdownView::notifyContentHeightChanged() {
    m_contentHeightNotifyPending = false;
    emit contentHeightChanged();
}

// Qt's Markdown importer makes real QTextTables and a flat sequence of
// blocks, but it gives headings and code no space of their own and leaves
// paragraphs with the text engine's default margins. This gives each kind of
// element the vertical rhythm a reader expects, scaled with the text size:
//
//   heading      generous space above, a smaller gap below
//   paragraph    a blank-ish line after
//   list         items sit together; the list itself gets the paragraph gap
//   quote        indented, with a paragraph-sized gap after
//   code / rule  airy above and below
//   table        space around the frame, and no spacing inside its cells
//
// Margins add up in QTextDocument, so the numbers describe the half-gap each
// element contributes and adjacent elements share the space between them.
void MarkdownView::styleDocument() const {
    // Each format change invalidates the document layout, and the view has
    // already been painted once by the time a file arrives, so on a large
    // document every block would relayout the whole page again. One edit
    // block defers the relayout until all of the styling is in place.
    QTextCursor styleEdit(&m_document);
    styleEdit.beginEditBlock();

    QList<QTextTable *> tables;
    appendTables(m_document.rootFrame(), tables);

    const QColor border = m_borderColor.isValid()
        ? m_borderColor
        : QColor(m_textColor.red(), m_textColor.green(), m_textColor.blue(), 70);
    const QColor header = m_headerColor.isValid()
        ? m_headerColor
        : blend(m_backgroundColor, m_textColor, 0.06);
    const int padding = qBound(4, qRound(m_fontPixelSize * 0.35), 14);
    const qreal em = qMax<qreal>(1, m_fontPixelSize);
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
        format.setTopMargin(qRound(0.7 * em));
        format.setBottomMargin(qRound(0.7 * em));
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

    bool firstContentBlock = true;
    for (QTextBlock block = m_document.begin(); block.isValid(); block = block.next()) {
        QTextBlockFormat format = block.blockFormat();
        const bool inTable = QTextCursor(block).currentTable() != nullptr;
        const bool empty = block.text().trimmed().isEmpty();
        const bool rule = format.hasProperty(QTextFormat::BlockTrailingHorizontalRulerWidth);
        // Check the code flags before the empty test: a blank line inside a
        // fence is an empty block that still belongs to the code block.
        const bool fenced = format.hasProperty(QTextFormat::BlockCodeFence);
        const bool code = fenced || format.nonBreakableLines();
        QTextList *list = QTextCursor(block).currentList();
        const bool quote = format.intProperty(QTextFormat::BlockQuoteLevel) > 0;
        const bool previousCode = block.previous().isValid() && isCodeBlock(block.previous());
        const bool nextCode = block.next().isValid() && isCodeBlock(block.next());

        // Qt's importer gives links a fixed blue; take the theme's color.
        // Inline code outside a fence gets the same panel shade as tables so
        // it stays distinct even when prose already uses a monospace font.
        QList<FormatRange> inlineCode;
        QTextCharFormat codeFormat;
        codeFormat.setBackground(header);
        for (auto it = block.begin(); !it.atEnd(); ++it) {
            const QTextFragment fragment = it.fragment();
            if (!fragment.isValid())
                continue;
            if (fragment.charFormat().isAnchor()) {
                QTextCursor cursor(block);
                cursor.setPosition(fragment.position());
                cursor.setPosition(fragment.position() + fragment.length(),
                                   QTextCursor::KeepAnchor);
                QTextCharFormat linkFormat;
                linkFormat.setForeground(link);
                linkFormat.setFontUnderline(true);
                cursor.mergeCharFormat(linkFormat);
            }
            if (!code && fragment.charFormat().fontFixedPitch())
                inlineCode.append({fragment.position(), fragment.length(), codeFormat});
        }
        applyCharFormatRanges(m_document, inlineCode);

        qreal top = 0;
        qreal bottom = 0.8 * em;
        if (inTable) {
            // Cell padding is the table's spacing; block margins here would
            // stretch every row.
            top = bottom = 0;
        } else if (code) {
            // Code lines read as one panel: gap before the first and after
            // the last, but nothing between (blank lines included).
            top = previousCode ? 0 : 0.8 * em;
            bottom = nextCode ? 0 : 0.9 * em;
            format.setBackground(header);
            // Fenced code keeps BlockCodeFence, so it is safe to let long
            // lines wrap inside the reading column after this detection.
            if (fenced)
                format.setNonBreakableLines(false);
        } else if (empty && !rule) {
            // The importer leaves empty blocks around tables and code; they
            // must not add space on top of the element's own margins.
            top = bottom = 0;
        } else if (format.headingLevel() > 0) {
            switch (format.headingLevel()) {
            case 1: top = 1.3 * em; bottom = 0.65 * em; break;
            case 2: top = 1.15 * em; bottom = 0.55 * em; break;
            case 3: top = 1.0 * em; bottom = 0.5 * em; break;
            case 4: top = 0.85 * em; bottom = 0.45 * em; break;
            default: top = 0.75 * em; bottom = 0.4 * em; break;
            }
        } else if (rule) {
            top = 0.9 * em;
            bottom = 0.9 * em;
        } else if (list) {
            // Items in one list read as a block: no gap between them, then a
            // paragraph-sized gap after the last item. Nested lists use their
            // own QTextList, so only a block that leaves lists entirely ends
            // the group.
            top = 0;
            bottom = 0;
            const QTextBlock next = block.next();
            if (!next.isValid() || QTextCursor(next).currentList() == nullptr)
                bottom = 0.8 * em;
        } else if (quote) {
            bottom = 0.6 * em;
        }

        // The view already supplies the page's top margin, so the first
        // element should not add a heading's worth of space above it.
        if (firstContentBlock && (!empty || code || rule)) {
            top = 0;
            firstContentBlock = false;
        }

        if (!qFuzzyCompare(format.lineHeight(), qreal(140))
                || format.lineHeightType() != QTextBlockFormat::ProportionalHeight) {
            format.setLineHeight(140, QTextBlockFormat::ProportionalHeight);
        }
        format.setTopMargin(top);
        format.setBottomMargin(bottom);
        QTextCursor cursor(block);
        cursor.setBlockFormat(format);
    }
    styleEdit.endEditBlock();
}

QSizeF MarkdownView::naturalImageSize(const QString &name) const {
    QUrl url(name);
    if (url.isRelative() && m_baseUrl.isValid())
        url = m_baseUrl.resolved(url);
    const QString key = url.isValid() ? url.toString() : name;
    const auto cached = m_imageSizes.constFind(key);
    if (cached != m_imageSizes.constEnd())
        return cached.value();

    QSizeF size;
    const QVariant resource = m_document.resource(QTextDocument::ImageResource, url);
    if (resource.canConvert<QImage>()) {
        const QImage image = resource.value<QImage>();
        if (!image.isNull())
            size = QSizeF(image.width(), image.height());
    }
    m_imageSizes.insert(key, size);
    return size;
}

// Images arrive at their natural size but must never spill out of the
// reading column. The natural sizes are cached, so a width change only
// re-clamps the formats and never parses the Markdown again.
void MarkdownView::clampImages() const {
    QList<FormatRange> pending;
    for (QTextBlock block = m_document.begin(); block.isValid(); block = block.next()) {
        for (auto it = block.begin(); !it.atEnd(); ++it) {
            const QTextFragment fragment = it.fragment();
            if (!fragment.isValid() || !fragment.charFormat().isImageFormat())
                continue;
            QTextImageFormat image = fragment.charFormat().toImageFormat();
            const QSizeF natural = naturalImageSize(image.name());
            if (!natural.isValid() || natural.width() <= 0 || natural.height() <= 0)
                continue;

            const qreal width = qMin(natural.width(), qMax<qreal>(1, m_columnWidth));
            const qreal height = natural.height() * width / natural.width();
            if (qFuzzyCompare(image.width(), width) && qFuzzyCompare(image.height(), height))
                continue;
            image.setWidth(width);
            image.setHeight(height);
            pending.append({fragment.position(), fragment.length(), image});
        }
    }
    applyCharFormatRanges(m_document, pending);
}

void MarkdownView::updatePolish() {
    if (!isVisible())
        return;

    m_polishing = true;
    ensureUpToDate();
    if (m_frameDirty) {
        renderFrame();
        m_frameDirty = false;
        m_textureDirty = true;
        update();
    }
    m_polishing = false;
}

QSGNode *MarkdownView::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *) {
    if (m_frameImage.isNull() || width() <= 0 || height() <= 0 || !window()) {
        delete oldNode;
        m_textureDirty = false;
        return nullptr;
    }

    auto *node = static_cast<QSGSimpleTextureNode *>(oldNode);
    const bool created = !node;
    if (created) {
        node = new QSGSimpleTextureNode;
        node->setOwnsTexture(true);
        node->setFiltering(QSGTexture::Linear);
    }

    if (created || m_textureDirty) {
        QSGTexture *texture = window()->createTextureFromImage(
            m_frameImage, QQuickWindow::TextureHasAlphaChannel);
        if (!texture) {
            if (created)
                delete node;
            else
                delete oldNode;
            return nullptr;
        }
        node->setTexture(texture);
        m_textureDirty = false;
    }

    const qreal dpr = m_frameImage.devicePixelRatio() > 0
        ? m_frameImage.devicePixelRatio()
        : qreal(1.0);
    const QRectF targetRect = boundingRect();
    const QRectF sourceRect(0, 0,
                            qMin<qreal>(m_frameImage.width(), targetRect.width() * dpr),
                            qMin<qreal>(m_frameImage.height(), targetRect.height() * dpr));
    node->setRect(targetRect);
    node->setSourceRect(sourceRect);
    return node;
}

void MarkdownView::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) {
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size())
        requestRepaint();
}

void MarkdownView::itemChange(ItemChange change, const ItemChangeData &value) {
    QQuickItem::itemChange(change, value);
    if (change == ItemVisibleHasChanged) {
        if (value.boolValue) {
            requestRepaint();
        } else {
            m_frameImage = QImage();
            m_frameDirty = true;
            m_textureDirty = true;
        }
    } else if (change == ItemDevicePixelRatioHasChanged) {
        requestRepaint();
    } else if (change == ItemSceneChange) {
        if (value.window != nullptr) {
            requestRepaint();
        } else {
            m_frameImage = QImage();
            m_frameDirty = true;
            m_textureDirty = true;
        }
    }
}
