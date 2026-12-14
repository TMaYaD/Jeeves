/// The Estimates surfaces' palette.
///
/// Shared by the Estimates card and the Estimates page, so the two read as
/// one surface.
///
/// The rule the palette follows: **no colour carries a verdict here.**
/// DESIGN.md spends amber on "worth your eye" and red on "a passed limit",
/// and neither is true of an estimate. So a figure and a trend are ink and
/// grey, and the words carry the meaning.
///
/// The two colours that do appear — the estimate blue and the logged green —
/// name *what* a number is, not how it went: the blue chip is always the
/// estimate and the green chip is always the logged time, whichever way the
/// two came out. That is the one deliberate difference from the Evening
/// Shutdown Settled row, which colours its Actual chip by the ratio.
library;

import 'package:flutter/material.dart';

/// The base text colour.
const Color estimatesInk = Color(0xFF1A1A2E);

/// The secondary text colour.
const Color estimatesSecondaryText = Color(0xFF4B5563);

/// The muted text colour: labels and chrome.
const Color estimatesMutedText = Color(0xFF6B7280);

/// A card's border.
const Color estimatesBorder = Color(0xFFE5E7EB);

/// A hairline, between the rows of a card.
const Color estimatesHairline = Color(0xFFF3F4F6);

/// The subtle surface, under a selected card.
const Color estimatesSubtleSurface = Color(0xFFF9FAFB);

/// The brand colour: a selected card's border and its label.
const Color estimatesBrand = Color(0xFF2667B7);

/// The brand's soft fill: a selected card.
const Color estimatesBrandSoft = Color(0xFFEFF6FF);

/// The estimate's colour: what was planned.
const Color estimatesEstimateBlue = Color(0xFF2563EB);

/// The logged time's colour: what it took.
const Color estimatesLoggedGreen = Color(0xFF16A34A);

/// A counted Outcome's row fill.
const Color estimatesDoneRowFill = Color(0xFFF0FDF4);

/// A counted Outcome's row border.
const Color estimatesDoneRowBorder = Color(0xFFD1FAE5);

/// Numbers line up in a column, so the figures read as figures.
const List<FontFeature> estimatesTabularFigures = [
  FontFeature.tabularFigures(),
];

/// The small capital label a card opens with.
const TextStyle estimatesEyebrowStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w700,
  letterSpacing: 1.76,
  color: estimatesMutedText,
);

/// The figure a card leads with.
const TextStyle estimatesHeadlineStyle = TextStyle(
  fontSize: 28,
  fontWeight: FontWeight.w700,
  letterSpacing: -0.28,
  height: 1.15,
  color: estimatesInk,
  fontFeatures: estimatesTabularFigures,
);

/// The line under the headline.
const TextStyle estimatesSublineStyle = TextStyle(
  fontSize: 14,
  color: estimatesSecondaryText,
);

/// A period's name.
const TextStyle estimatesPeriodLabelStyle = TextStyle(
  fontSize: 13,
  color: estimatesMutedText,
);

/// A period's figure.
const TextStyle estimatesPeriodFigureStyle = TextStyle(
  fontSize: 13,
  fontWeight: FontWeight.w600,
  color: estimatesInk,
  fontFeatures: estimatesTabularFigures,
);

/// A period with nothing in it.
const TextStyle estimatesNoDataStyle = TextStyle(
  fontSize: 13,
  color: estimatesMutedText,
);

/// The empty state's first line.
const TextStyle estimatesEmptyFirstStyle = TextStyle(
  fontSize: 15,
  fontWeight: FontWeight.w700,
  color: estimatesInk,
);

/// The empty state's second line.
const TextStyle estimatesEmptySecondStyle = TextStyle(
  fontSize: 13,
  fontWeight: FontWeight.w500,
  color: estimatesMutedText,
);
