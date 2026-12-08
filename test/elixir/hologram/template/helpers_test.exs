defmodule Hologram.Template.HelpersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Template.Helpers

  # Kept as a separate copy of the list in lib, on purpose: a test that looped the module's own map
  # would pass no matter how an entry was spelled there.
  @svg_adjusted_tag_names %{
    "altglyph" => "altGlyph",
    "altglyphdef" => "altGlyphDef",
    "altglyphitem" => "altGlyphItem",
    "animatecolor" => "animateColor",
    "animatemotion" => "animateMotion",
    "animatetransform" => "animateTransform",
    "clippath" => "clipPath",
    "feblend" => "feBlend",
    "fecolormatrix" => "feColorMatrix",
    "fecomponenttransfer" => "feComponentTransfer",
    "fecomposite" => "feComposite",
    "feconvolvematrix" => "feConvolveMatrix",
    "fediffuselighting" => "feDiffuseLighting",
    "fedisplacementmap" => "feDisplacementMap",
    "fedistantlight" => "feDistantLight",
    "fedropshadow" => "feDropShadow",
    "feflood" => "feFlood",
    "fefunca" => "feFuncA",
    "fefuncb" => "feFuncB",
    "fefuncg" => "feFuncG",
    "fefuncr" => "feFuncR",
    "fegaussianblur" => "feGaussianBlur",
    "feimage" => "feImage",
    "femerge" => "feMerge",
    "femergenode" => "feMergeNode",
    "femorphology" => "feMorphology",
    "feoffset" => "feOffset",
    "fepointlight" => "fePointLight",
    "fespecularlighting" => "feSpecularLighting",
    "fespotlight" => "feSpotLight",
    "fetile" => "feTile",
    "feturbulence" => "feTurbulence",
    "foreignobject" => "foreignObject",
    "glyphref" => "glyphRef",
    "lineargradient" => "linearGradient",
    "radialgradient" => "radialGradient",
    "textpath" => "textPath"
  }

  # Kept as a separate copy of the table in lib, for the same reason.
  @svg_adjusted_attribute_names %{
    "attributename" => "attributeName",
    "attributetype" => "attributeType",
    "basefrequency" => "baseFrequency",
    "baseprofile" => "baseProfile",
    "calcmode" => "calcMode",
    "clippathunits" => "clipPathUnits",
    "diffuseconstant" => "diffuseConstant",
    "edgemode" => "edgeMode",
    "filterunits" => "filterUnits",
    "glyphref" => "glyphRef",
    "gradienttransform" => "gradientTransform",
    "gradientunits" => "gradientUnits",
    "kernelmatrix" => "kernelMatrix",
    "kernelunitlength" => "kernelUnitLength",
    "keypoints" => "keyPoints",
    "keysplines" => "keySplines",
    "keytimes" => "keyTimes",
    "lengthadjust" => "lengthAdjust",
    "limitingconeangle" => "limitingConeAngle",
    "markerheight" => "markerHeight",
    "markerunits" => "markerUnits",
    "markerwidth" => "markerWidth",
    "maskcontentunits" => "maskContentUnits",
    "maskunits" => "maskUnits",
    "numoctaves" => "numOctaves",
    "pathlength" => "pathLength",
    "patterncontentunits" => "patternContentUnits",
    "patterntransform" => "patternTransform",
    "patternunits" => "patternUnits",
    "pointsatx" => "pointsAtX",
    "pointsaty" => "pointsAtY",
    "pointsatz" => "pointsAtZ",
    "preservealpha" => "preserveAlpha",
    "preserveaspectratio" => "preserveAspectRatio",
    "primitiveunits" => "primitiveUnits",
    "refx" => "refX",
    "refy" => "refY",
    "repeatcount" => "repeatCount",
    "repeatdur" => "repeatDur",
    "requiredextensions" => "requiredExtensions",
    "requiredfeatures" => "requiredFeatures",
    "specularconstant" => "specularConstant",
    "specularexponent" => "specularExponent",
    "spreadmethod" => "spreadMethod",
    "startoffset" => "startOffset",
    "stddeviation" => "stdDeviation",
    "stitchtiles" => "stitchTiles",
    "surfacescale" => "surfaceScale",
    "systemlanguage" => "systemLanguage",
    "tablevalues" => "tableValues",
    "targetx" => "targetX",
    "targety" => "targetY",
    "textlength" => "textLength",
    "viewbox" => "viewBox",
    "viewtarget" => "viewTarget",
    "xchannelselector" => "xChannelSelector",
    "ychannelselector" => "yChannelSelector",
    "zoomandpan" => "zoomAndPan"
  }

  describe "attribute_name_spelling/2" do
    test "HTML attribute name" do
      assert attribute_name_spelling("tabIndex", :html) == "tabindex"
      assert attribute_name_spelling("viewBox", :html) == "viewbox"
      assert attribute_name_spelling("definitionURL", :html) == "definitionurl"
    end

    test "SVG attribute name whose case the parser restores" do
      assert attribute_name_spelling("viewbox", :svg) == "viewBox"
      assert attribute_name_spelling("VIEWBOX", :svg) == "viewBox"
    end

    test "SVG attribute name the parser leaves in lower case" do
      assert attribute_name_spelling("strokeWidth", :svg) == "strokewidth"
      assert attribute_name_spelling("definitionURL", :svg) == "definitionurl"
    end

    test "MathML attribute name" do
      assert attribute_name_spelling("definitionurl", :math) == "definitionURL"
      assert attribute_name_spelling("viewBox", :math) == "viewbox"
    end

    test "leaves non-ASCII letters alone, as the parser does" do
      assert attribute_name_spelling("data-É", :html) == "data-É"
    end

    test "every SVG attribute name whose case the parser restores" do
      for {lowercased, restored} <- @svg_adjusted_attribute_names do
        assert attribute_name_spelling(lowercased, :svg) == restored
        assert attribute_name_spelling(restored, :html) == lowercased
      end
    end
  end

  describe "namespace_dependent_attribute_name?/1" do
    test "every SVG attribute name whose case the parser restores, in each spelling" do
      for {lowercased, restored} <- @svg_adjusted_attribute_names do
        assert namespace_dependent_attribute_name?(lowercased)
        assert namespace_dependent_attribute_name?(restored)
      end
    end

    test "MathML attribute name whose case the parser restores, in each spelling" do
      assert namespace_dependent_attribute_name?("definitionurl")
      assert namespace_dependent_attribute_name?("definitionURL")
    end

    test "other spelling of a name whose case the parser restores" do
      refute namespace_dependent_attribute_name?("VIEWBOX")
    end

    test "attribute name spelled the same everywhere" do
      refute namespace_dependent_attribute_name?("class")
    end
  end

  describe "namespace_dependent_tag_name?/1" do
    test "every SVG tag name whose case the parser restores, in each spelling" do
      for {lowercased, restored} <- @svg_adjusted_tag_names do
        assert namespace_dependent_tag_name?(lowercased)
        assert namespace_dependent_tag_name?(restored)
      end
    end

    test "other spelling of a name whose case the parser restores" do
      refute namespace_dependent_tag_name?("LINEARGRADIENT")
    end

    test "tag name spelled the same everywhere" do
      refute namespace_dependent_tag_name?("div")
    end
  end

  describe "tag_name_spelling/2" do
    test "HTML tag name" do
      assert tag_name_spelling("dIV", :html) == "div"
      assert tag_name_spelling("linearGradient", :html) == "lineargradient"
    end

    test "MathML tag name" do
      assert tag_name_spelling("linearGradient", :math) == "lineargradient"
    end

    test "SVG tag name" do
      assert tag_name_spelling("lineargradient", :svg) == "linearGradient"
      assert tag_name_spelling("PATH", :svg) == "path"
    end

    test "every SVG tag name whose case the parser restores" do
      for {lowercased, restored} <- @svg_adjusted_tag_names do
        assert tag_name_spelling(lowercased, :svg) == restored
        assert tag_name_spelling(restored, :html) == lowercased
      end
    end
  end

  describe "tag_type/1" do
    test "element" do
      assert tag_type("div") == :element
    end

    test "component" do
      assert tag_type("MyComponent") == :component
    end
  end

  describe "void_element?/1" do
    test "void HTML element" do
      assert void_element?("br")
    end

    test "non-void HTML element" do
      refute void_element?("div")
    end

    test "slot element" do
      assert void_element?("slot")
    end

    test "SVG element that can be self-closed" do
      refute void_element?("path")
    end

    test "window element" do
      assert void_element?("window")
    end

    test "document element" do
      assert void_element?("document")
    end
  end
end
