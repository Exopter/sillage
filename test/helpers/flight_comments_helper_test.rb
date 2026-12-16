require "test_helper"

class FlightCommentsHelperTest < ActionView::TestCase
  test "renders a debrief summary as labelled rows" do
    html = debrief_summary("- **Positives:** Stable exit.\n- **Difficultés :** Buffeting at 165 km/h.\n\nFree line")
    fragment = Nokogiri::HTML5.fragment(html)

    assert_equal 3, fragment.css("ul.flight-debrief-summary > li").size
    assert_equal %w[Positives Difficultés], fragment.css("li strong").map(&:text)
    assert_includes fragment.css("li").first.text, "Stable exit."
    assert_equal "Free line", fragment.css("li").last.text
  end

  test "renders plain labelled lines and leaves times and unlabelled text alone" do
    html = debrief_summary("Positives: Stable exit.\nProchaine action : Essayer avec le siège.\nExit at 12:30 was late.")
    fragment = Nokogiri::HTML5.fragment(html)

    assert_equal [ "Positives", "Prochaine action" ], fragment.css("li strong").map(&:text)
    assert_equal "Exit at 12:30 was late.", fragment.css("li").last.text
  end

  test "escapes markup in a debrief summary" do
    html = debrief_summary("- **<b>x</b>:** <script>alert(1)</script>")

    assert_not_includes html, "<script>"
    assert_not_includes html, "<b>"
    assert_includes html, "&lt;script&gt;"
  end

  test "renders grouped notes and the actions as a to-do list" do
    html = debrief_summary("Opening:\n- Drogue out immediately\n- Altimeter: not readable\n\nActions:\n- Set the brakes about 5 cm shorter\n- Find how to fly under the drogue?\nEmpty:\n")
    fragment = Nokogiri::HTML5.fragment(html)

    assert_equal 2, fragment.css("ul.flight-debrief-summary > li").size
    assert_equal %w[Opening Actions], fragment.css("ul.flight-debrief-summary > li > strong").map(&:text)
    assert_equal [ "Drogue out immediately", "Altimeter: not readable" ], fragment.css("li:not(.is-actions) .flight-debrief-notes > li").map(&:text)
    assert_equal 2, fragment.css("li.is-actions .flight-debrief-notes > li").size
  end

  test "recognises the French actions label" do
    fragment = Nokogiri::HTML5.fragment(debrief_summary("Prochaines actions :\n- Raccourcir les freins"))

    assert_equal 1, fragment.css("li.is-actions").size
  end

  test "joins a repeated label into its first group and keeps the actions last" do
    html = debrief_summary("Flight:\n- Warm layers worked\nActions:\n- Shorten the brakes\nOpening:\n- Drogue out\nflight:\n- Flares more powerful")
    fragment = Nokogiri::HTML5.fragment(html)

    assert_equal %w[Flight Opening Actions], fragment.css("ul.flight-debrief-summary > li > strong").map(&:text)
    assert_equal [ "Warm layers worked", "Flares more powerful" ], fragment.css("ul.flight-debrief-summary > li:first-child .flight-debrief-notes > li").map(&:text)
  end
end
