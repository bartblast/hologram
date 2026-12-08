defmodule Hologram.Template.Helpers do
  @moduledoc false

  # See: https://html.spec.whatwg.org/multipage/syntax.html#void-elements
  @void_html_elements [
    "area",
    "base",
    "br",
    "col",
    "embed",
    "hr",
    "img",
    "input",
    "link",
    "meta",
    "param",
    "source",
    "track",
    "wbr"
  ]

  # The attribute names whose case the HTML parser restores on an SVG element. Everywhere else an
  # attribute name has no case: the tokenizer lowercases it, and only these names are given their
  # spelling back.
  #
  # WARNING: must match SVG_ADJUSTED_ATTRIBUTE_NAMES in the client (renderer.mjs).
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-attributes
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

  # The attribute names whose case the HTML parser restores on a MathML element.
  #
  # WARNING: must match MATHML_ADJUSTED_ATTRIBUTE_NAMES in the client (renderer.mjs).
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#adjust-mathml-attributes
  @mathml_adjusted_attribute_names %{"definitionurl" => "definitionURL"}

  # The tag names whose case the HTML parser restores inside <svg>. Everywhere else a tag name has
  # no case at all: the tokenizer lowercases it before anything else sees it, and only these names
  # are given their spelling back.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-tag-name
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

  @doc """
  Returns how an attribute name is spelled on an element in the given namespace once the HTML
  parser has read it.

  ## Examples

      iex> attribute_name_spelling("viewbox", :svg)
      "viewBox"

      iex> attribute_name_spelling("viewBox", :html)
      "viewbox"
  """
  @spec attribute_name_spelling(String.t(), :html | :math | :svg) :: String.t()
  def attribute_name_spelling(name, namespace) do
    downcased = String.downcase(name, :ascii)

    namespace
    |> adjusted_attribute_names()
    |> Map.get(downcased, downcased)
  end

  @doc """
  Spells a tag name the way the HTML parser would.

  ## Examples

      iex> normalize_tag_name("DIV")
      "div"

      iex> normalize_tag_name("lineargradient")
      "linearGradient"
  """
  @spec normalize_tag_name(String.t()) :: String.t()
  def normalize_tag_name(tag_name) do
    downcased = String.downcase(tag_name)

    Map.get(@svg_adjusted_tag_names, downcased, downcased)
  end

  @doc """
  Returns how a tag name is spelled in the given namespace once the HTML parser has read it.

  ## Examples

      iex> tag_name_spelling("lineargradient", :svg)
      "linearGradient"

      iex> tag_name_spelling("linearGradient", :html)
      "lineargradient"
  """
  @spec tag_name_spelling(String.t(), :html | :math | :svg) :: String.t()
  def tag_name_spelling(tag_name, :svg) do
    downcased = String.downcase(tag_name, :ascii)

    Map.get(@svg_adjusted_tag_names, downcased, downcased)
  end

  def tag_name_spelling(tag_name, _namespace), do: String.downcase(tag_name, :ascii)

  @doc """
  Determines whether the given tag is an element or a component.

  ## Examples

      iex> tag_type("div")
      :element

      iex> tag_type("MyComponent")
      :component
  """
  @spec tag_type(String.t()) :: :component | :element
  def tag_type(<<first_char::binary-size(1), _rest::binary>>) do
    if String.downcase(first_char) == first_char do
      :element
    else
      :component
    end
  end

  @doc """
  Determines whether the given tag name belongs to a void element.

  ## Examples

      iex> void_element?("br")
      true

      iex> void_element?("div")
      false
  """
  @spec void_element?(String.t()) :: boolean
  def void_element?(tag_name) do
    tag_name in @void_html_elements || tag_name in ["slot", "window", "document"]
  end

  defp adjusted_attribute_names(:math), do: @mathml_adjusted_attribute_names

  defp adjusted_attribute_names(:svg), do: @svg_adjusted_attribute_names

  defp adjusted_attribute_names(:html), do: %{}
end
