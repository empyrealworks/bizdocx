import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';

import '../env/env.dart';
import '../models/document_asset.dart';
import '../models/user_context.dart';
import '../models/document_template.dart';
import '../models/user_profile.dart';

class AiGenerationService {
  AiGenerationService._();
  static final AiGenerationService instance = AiGenerationService._();

  static final _apiKey = Env.geminiApiKey;

  // Model ID Constants - GA/Stable versions preferred for 3.x
  static const _modelPro = 'gemini-3.1-pro';
  static const _modelFlash36 = 'gemini-3.6-flash';
  static const _modelFlashLite35 = 'gemini-3.5-flash-lite';
  static const _modelImagePro = 'gemini-3.1-flash-image';

  // Base URLs
  static const _baseUrl = 'https://generativelanguage.googleapis.com/v1beta/models';

  String _getTextModel(UserTier tier) {
    switch (tier) {
      case UserTier.agency:
        return _modelPro;
      case UserTier.solopreneur:
        return _modelFlash36;
      case UserTier.free:
      default:
        return _modelFlashLite35;
    }
  }

  String _getThinkingLevel(String model, {bool isComplex = false}) {
    if (model == _modelFlashLite35) return 'minimal';
    if (model == _modelPro) return 'high';
    // Default for 3.5 Flash is medium, but we can bump it for complex tasks
    return isComplex ? 'high' : 'medium';
  }

  String _getImageModel(UserTier tier) {
    return _modelImagePro;
  }

  // ── Structural Document Generation ────────────────────────────────────────
  Future<String> generateStructuralDocument({
    required String userPrompt,
    required DocumentType documentType,
    required UserContext context,
    required UserTier tier,
    DocumentTemplate? template,
    String? orientation,
    PaperSize paperSize = PaperSize.a4,
  }) async {
    final model = _getTextModel(tier);
    final thinkingLevel = _getThinkingLevel(model, isComplex: documentType == DocumentType.proposal || documentType == DocumentType.contract);
    final prompt = _buildStructuralPrompt(
      userPrompt: userPrompt,
      documentType: documentType,
      context: context,
      template: template,
      orientation: orientation,
      paperSize: paperSize,
    );
    debugPrint('[AI] Structural prompt length: ${prompt.length} using $model ($thinkingLevel)');
    return _callGenerateContent(model, prompt, thinkingLevel: thinkingLevel);
  }

  // ── Iterative Refinement ─────────────────────────────────────────────────
  Future<String> refineStructuralDocument({
    required String existingHtml,
    required String refinementPrompt,
    required DocumentType documentType,
    required UserContext context,
    required UserTier tier,
    PaperSize paperSize = PaperSize.a4,
  }) async {
    final model = _getTextModel(tier);
    final thinkingLevel = _getThinkingLevel(model, isComplex: true); // Refinement is iterative/agentic
    final logoInstruction = _logoInstruction(context, documentType);

    final continuousInstruction = paperSize == PaperSize.continuous
        ? '\nCONTINUOUS MODE MANDATE: This document must be a single, long, flowing page. AVOID all page-break CSS properties (like page-break-after, page-break-inside). The content should NEVER be split into separate pages. Ensure the container grows with its content.\n'
        : '';

    final primaryColor = context.brandColors.isNotEmpty ? context.brandColors.first : '#000000';

    final prompt = '''
You are an expert business document designer. A user wants to refine an existing HTML document.

CURRENT DATE: ${DateTime.now().toLocal()}

BUSINESS CONTEXT:
- Company: ${context.companyName}
- Mission: ${context.mission}
- Brand Colors: ${context.brandColors.join(', ')}
- Address: ${context.businessAddress}
- Email: ${context.businessEmail}
- Phone: ${context.businessPhone}
- Website: ${context.website}
- Country: ${context.country}
${logoInstruction.isNotEmpty ? '\n$logoInstruction\n' : ''}
DOCUMENT TYPE: ${documentType.name}
$continuousInstruction
REFINEMENT REQUEST: "$refinementPrompt"

EXISTING DOCUMENT HTML:
$existingHtml

PAGINATION MANDATE:
- Maintain the manual pagination strategy.
- Each page must be wrapped in a `<div class="page-container" style="...">` with `page-break-after: always`.
- If refinement adds content that exceeds the current page, you MUST create a new page wrapper.
- CRITICAL: Never split logical blocks between page wrappers.
- For all primary accents, use the CSS variable `--cv-primary: $primaryColor;`.

SMART FIELDS MANDATE:
Ensure all business variables (Client Name, Dates, Totals, etc.) are wrapped in <span data-smart-field="key"> elements. Preserve existing spans unless the refinement explicitly changes their content.

INSTRUCTIONS:
1. Apply ONLY the changes described in the refinement request.
2. Keep all unchanged sections exactly as they are.
3. Maintain the same visual design, layout, and inline CSS.
4. AVOID 'display: grid' — use Flexbox or HTML tables for layout.
5. FIXED DIMENSIONS: Maintain the fixed dimensions and page wrappers defined in the existing document.
6. Return ONLY the complete updated HTML starting with <!DOCTYPE html>.
7. Do NOT wrap the output in markdown code fences.
''';

    debugPrint('[AI] Refinement prompt length: ${prompt.length} using $model ($thinkingLevel)');
    return _callGenerateContent(model, prompt, thinkingLevel: thinkingLevel);
  }

  // ── Graphical Asset Generation ───────────────────────────────
  Future<Uint8List> generateImage({
    required String userPrompt,
    required UserContext context,
    required UserTier tier,
    DocumentTemplate? template,
    String? aspectRatio,
  }) async {
    final model = _getImageModel(tier);
    final templateInstruction = template != null 
        ? '\nTEMPLATE STYLE: ${template.name} - ${template.promptInstructions}\n' 
        : '';
        
    final instruction = '''
Refine the following user request into a highly detailed, professional prompt for image generation.
The final image should be a professional business asset (logo or icon).
Output ONLY the refined prompt, no preamble.

CONTEXT:
- Business: ${context.companyName}
- Mission: ${context.mission}
- Brand Colors: ${context.brandColors.join(', ')}
$templateInstruction
DESIRED ASPECT RATIO: ${aspectRatio ?? '1:1'}
USER REQUEST: $userPrompt

INSTRUCTION FOR REFINEMENT:
- Incorporate the DESIRED ASPECT RATIO into the visual description (e.g., describe the composition as being wide, tall, or square).
- Do not mention the text "aspect ratio" in the final prompt, but describe the framing and layout accordingly.
''';

    final refinedPrompt = await _refinePromptWithAi(instruction, tier);
    debugPrint('[AI Image] Refined Prompt: $refinedPrompt using $model');
    
    final payload = {
      'contents': [
        {
          'parts': [
            {'text': refinedPrompt}
          ]
        }
      ],
      'generationConfig': {
        // Sampling parameters (temperature, top_p, top_k) removed for 3.x
      }
    };

    final url = '$_baseUrl/$model:generateContent?key=$_apiKey';
    final response = await _post(url, payload);
    
    try {
      final candidates = response['candidates'] as List;
      if (candidates.isEmpty) throw Exception('No image candidates returned.');

      final parts = candidates[0]['content']['parts'] as List;
      final imagePart = parts.firstWhere((p) => p.containsKey('inlineData'), orElse: () => null);

      if (imagePart == null) {
        throw Exception('AI model did not return image data. Check if prompt violated safety filters.');
      }

      final base64String = imagePart['inlineData']['data'] as String;
      return base64Decode(base64String);
    } catch (e) {
      debugPrint('[AI Image] Error parsing response: $e');
      throw Exception('Image generation failed: invalid response schema or content.');
    }
  }

  // ── Scanned Document Intelligence ──────────────────────────────────────────

  Future<Map<String, dynamic>> analyzeScannedDocument({
    required Uint8List imageBytes,
    required UserContext context,
    required UserTier tier,
  }) async {
    const model = _modelPro; // Always use Pro for Vision/Extraction
    final logoInstruction = _logoInstruction(context, DocumentType.other);
    final primaryColor = context.brandColors.isNotEmpty ? context.brandColors.first : '#000000';

    final prompt = '''
Analyze the attached document image. Your goal is to extract all meaningful data and re-generate this document as a clean, professional, and brand-aligned HTML document.

BUSINESS CONTEXT (The User's Brand):
- Company: ${context.companyName}
- Brand Colors: ${context.brandColors.join(', ')}
- Address: ${context.businessAddress}
${logoInstruction.isNotEmpty ? '\n$logoInstruction\n' : ''}

PAGINATION STRATEGY:
- If the extracted content is long, you MUST manage pagination manually.
- Wrap EACH PAGE in a div: `<div class="page-container" style="width: 794px; min-height: 1123px; padding: 40px; box-sizing: border-box; display: flex; flex-direction: column; gap: 20px; page-break-after: always; background: white; position: relative; overflow: hidden; --cv-primary: $primaryColor;">`
- If the content fits on one page, just use one such wrapper.
- CRITICAL: Never split logical blocks between page wrappers.

SMART FIELDS MANDATE:
You MUST wrap every business variable in a <span data-smart-field="key"> tag.
Available Keys:
- client_name, business_name, date_created, due_date, invoice_number, proposal_title, total_amount, currency_symbol, line_item_description, signature.

Example: Total: <span data-smart-field="total_amount">\$450.00</span>

INSTRUCTIONS:
1. Extract all text, line items, dates, and totals from the scan.
2. Map this data into a high-fidelity HTML structure using the PAGINATION STRATEGY above.
3. Apply the user's BRAND COLORS and professional styling. For all primary accents, use the CSS variable `var(--cv-primary)`.
4. If a logo is provided in the context, embed it.
5. Use Flexbox for layout. No 'display: grid'.
6. Return a JSON object with exactly two keys:
   - "html": The complete HTML document starting with <!DOCTYPE html>.
   - "metadata": A JSON object containing:
     - "type": (e.g., "invoice", "proposal", "receipt")
     - "client": The name of the client/recipient identified in the scan.
     - "total": The grand total value (if applicable).
     - "date": The document date found in the scan.

Return ONLY the JSON object. No preamble, no markdown code fences.
''';

    final payload = {
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inlineData': {
                'mimeType': 'image/png',
                'data': base64Encode(imageBytes),
              }
            }
          ]
        }
      ],
      'generationConfig': {
        'thinking_config': {'thinking_level': 'high'}, // Vision/Extraction requires deep reasoning
        'responseMimeType': 'application/json',
      },
    };

    final url = '$_baseUrl/$model:generateContent?key=$_apiKey';
    final response = await _post(url, payload);
    
    try {
      final text = response['candidates'][0]['content']['parts'][0]['text'] as String;
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('[AI Scan] Error parsing response: $e');
      throw Exception('Failed to analyze scanned document');
    }
  }

  Future<Map<String, dynamic>> categorizeDocument({
    required String content,
    required List<String> recentClients,
    String? filename,
    String? businessMission,
  }) async {
    const model = _modelFlashLite35; // Always use Flash-Lite for high-frequency categorization

    final prompt = '''
Analyze the following document and determine its category and key metadata.
Use the document content, filename, and business context provided below.

DOCUMENT CONTENT:
$content

FILENAME: ${filename ?? 'Unknown'}

BUSINESS CONTEXT:
$businessMission

RECENT CLIENTS: ${recentClients.join(', ')}

INSTRUCTIONS:
1. Determine the document type based on content AND filename.
2. If the filename strongly suggests a type (e.g. contains "invoice"), prioritize that.
3. Identify the client/recipient name.
4. Extract key metadata if available.

Return a JSON object with:
- "type": One of [invoice, proposal, letterhead, businessCard, logo, icon, contract, other]
- "clientName": The identified client/recipient.
- "metadata": { "total_value": "...", "due_date": "...", "client_email": "..." }

Return ONLY the JSON object.
''';

    final payload = {
      'contents': [
        {
          'parts': [
            {'text': prompt}
          ]
        }
      ],
      'generationConfig': {
        'thinking_config': {'thinking_level': 'minimal'}, // Simple extraction/categorization
        'responseMimeType': 'application/json',
      },
    };

    final url = '$_baseUrl/$model:generateContent?key=$_apiKey';
    final response = await _post(url, payload);
    
    try {
      final text = response['candidates'][0]['content']['parts'][0]['text'] as String;
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('[AI Categorize] Error parsing response: $e');
      throw Exception('Failed to categorize document');
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  Future<String> _callGenerateContent(String model, String prompt, {String? thinkingLevel}) async {
    final payload = {
      'contents': [
        {
          'parts': [
            {'text': prompt}
          ]
        }
      ],
      'generationConfig': {
        'maxOutputTokens': 65536,
        if (thinkingLevel != null) 'thinking_config': {'thinking_level': thinkingLevel},
      },
    };

    final url = '$_baseUrl/$model:generateContent?key=$_apiKey';
    final response = await _post(url, payload);
    try {
      final text =
      response['candidates'][0]['content']['parts'][0]['text'] as String;
      return _stripMarkdownFences(text);
    } catch (e) {
      debugPrint('[AI] Error parsing response: $e');
      throw Exception('Failed to parse AI response');
    }
  }

  Future<Map<String, dynamic>> _post(
      String url, Map<String, dynamic> body) async {
    final client = HttpClient();
    try {
      final uri = Uri.parse(url);
      final request = await client.postUrl(uri);
      request.headers.set('Content-Type', 'application/json');
      request.add(utf8.encode(jsonEncode(body)));

      final response = await request.close();
      final responseBody = await response.transform(utf8.decoder).join();

      if (response.statusCode != 200) {
        debugPrint('[AI] HTTP ${response.statusCode}: $responseBody');
        throw Exception('AI Service Error: ${response.statusCode}');
      }

      return jsonDecode(responseBody) as Map<String, dynamic>;
    } finally {
      client.close();
    }
  }

  Future<String> _refinePromptWithAi(String instruction, UserTier tier) async {
    final model = _getTextModel(tier);
    return _callGenerateContent(model, instruction, thinkingLevel: 'low');
  }

  /// Document types where embedding the logo makes sense.
  static const _logoRelevantTypes = {
    DocumentType.invoice,
    DocumentType.proposal,
    DocumentType.letterhead,
    DocumentType.businessCard,
    DocumentType.contract,
    DocumentType.other,
  };

  /// Returns a non-empty instruction string if a logo is available and relevant.
  String _logoInstruction(UserContext context, DocumentType type) {
    if (context.logoStorageUrl == null ||
        context.logoStorageUrl!.isEmpty ||
        !_logoRelevantTypes.contains(type)) {
      return '';
    }
    return '''
COMPANY LOGO:
The company logo is available at the following URL. You MUST embed it in the document.
Use this exact img tag and place it prominently at the top (e.g. top-left of the header):
<img src="${context.logoStorageUrl}" alt="${context.companyName} Logo" style="max-height:70px; max-width:180px; object-fit:contain; display:block;" />
Do NOT use a placeholder — use the real URL above.''';
  }

  String _buildStructuralPrompt({
    required String userPrompt,
    required DocumentType documentType,
    required UserContext context,
    DocumentTemplate? template,
    String? orientation,
    PaperSize paperSize = PaperSize.a4,
  }) {
    final logoInstruction = _logoInstruction(context, documentType);
    
    // Calculate Dimensions (at 96 DPI)
    String width;
    String minHeight;
    String overflow = 'hidden';
    bool isLandscape = orientation == 'landscape';

    // Letterheads are ALWAYS Portrait A4
    if (documentType == DocumentType.letterhead) {
      isLandscape = false;
    }

    switch (paperSize) {
      case PaperSize.a3:
        width = isLandscape ? '1587px' : '1123px';
        minHeight = isLandscape ? '1123px' : '1587px';
        break;
      case PaperSize.a5:
        width = isLandscape ? '794px' : '559px';
        minHeight = isLandscape ? '559px' : '794px';
        break;
      case PaperSize.letter:
        width = isLandscape ? '1056px' : '816px';
        minHeight = isLandscape ? '816px' : '1056px';
        break;
      case PaperSize.legal:
        width = isLandscape ? '1344px' : '816px';
        minHeight = isLandscape ? '816px' : '1344px';
        break;
      case PaperSize.executive:
        width = isLandscape ? '1008px' : '696px';
        minHeight = isLandscape ? '696px' : '1008px';
        break;
      case PaperSize.tabloid:
        width = isLandscape ? '1632px' : '1056px';
        minHeight = isLandscape ? '1056px' : '1632px';
        break;
      case PaperSize.continuous:
        width = '794px'; // Maintain A4 width for consistency
        minHeight = 'auto'; // Allow single-page flow
        overflow = 'visible';
        break;
      case PaperSize.a4:
      default:
        width = isLandscape ? '1123px' : '794px';
        minHeight = isLandscape ? '794px' : '1123px';
        break;
    }

    // Business Cards have special small dimensions
    if (documentType == DocumentType.businessCard) {
      if (isLandscape) {
        width = '336px'; // 3.5 inches
        minHeight = '192px'; // 2 inches
      } else {
        width = '192px';
        minHeight = '336px';
      }
    }

    // Logos & Icons (if structural)
    if (documentType == DocumentType.logo || documentType == DocumentType.icon) {
      width = '512px';
      minHeight = '512px';
    }

    final templateInstruction = template != null 
        ? '\nSELECTED TEMPLATE: ${template.name}\nSTYLE INSTRUCTIONS: ${template.promptInstructions}\n' 
        : '';

    final continuousInstruction = paperSize == PaperSize.continuous
        ? '\nCONTINUOUS MODE MANDATE: This document must be a single, long, flowing page. AVOID all page-break CSS properties (like page-break-after, page-break-inside). The content should NEVER be split into separate pages. Ensure the container grows with its content.\n'
        : '';

    final primaryColor = context.brandColors.isNotEmpty ? context.brandColors.first : '#000000';

    return '''
You are an expert business designer and PDF-optimized HTML engineer.

CURRENT DATE: ${DateTime.now().toLocal()}

BUSINESS CONTEXT:
- Company: ${context.companyName}
- Mission: ${context.mission}
- Brand Colors: ${context.brandColors.join(', ')}
- Target Audience: ${context.targetAudience}
- Address: ${context.businessAddress}
- Email: ${context.businessEmail}
- Phone: ${context.businessPhone}
- Website: ${context.website}
- Country: ${context.country}
${logoInstruction.isNotEmpty ? '\n$logoInstruction\n' : ''}
DOCUMENT TYPE: ${documentType.name}
$templateInstruction
$continuousInstruction
USER REQUEST: $userPrompt

PAGINATION STRATEGY:
- If the content is long, you MUST manage pagination manually.
- Wrap EACH PAGE in a div: `<div class="page-container" style="width: $width; min-height: $minHeight; padding: ${documentType == DocumentType.businessCard ? '20px' : '40px'}; box-sizing: border-box; display: flex; flex-direction: column; gap: 20px; page-break-after: always; background: white; position: relative; overflow: $overflow; --cv-primary: $primaryColor;">`
- If the content fits on one page, just use one such wrapper.
- If it exceeds one page, create a second (or third) wrapper.
- CRITICAL: Never split a logical block (e.g., a section heading from its first item, or a single table row/bullet point) between these page wrappers. Move the whole block to the next page if it doesn't fit.

SMART FIELDS MANDATE:
Every high-frequency business variable MUST be wrapped in a <span data-smart-field="key"> element.
Required Keys:
- client_name: The name of the client/recipient.
- business_name: Your company name (${context.companyName}).
- date_created: The document creation date.
- due_date: The deadline or expiry date (if applicable).
- invoice_number: The unique ID for the document (if applicable).
- proposal_title: The main heading/title of the document.
- total_amount: The grand total or final price.
- currency_symbol: The symbol (e.g. \$, ₦, £).
- line_item_description: Text describing a product or service.
- signature: A placeholder for the user signature (usually at the bottom).

Example: Total Due: <span data-smart-field="total_amount">\$1,200.00</span>

TECHNICAL REQUIREMENTS FOR FIXED DIMENSIONS:
1. Output ONLY raw HTML with 100% inline CSS.
2. PAGINATION: Use the manual page wrappers described above.
3. NON-RESPONSIVE DESIGN: The layout MUST be fixed at the dimensions above. Do NOT use percentage widths for main structures; use pixels or fixed ratios.
4. Use Flexbox or HTML Tables for layout. NEVER use 'display: grid'.
5. For all primary accents, use the CSS variable `var(--cv-primary)`.
6. Design: clean, minimal, premium. Ample white space.
7. Professional typography: Use system fonts (serif headers, sans-serif body).
8. VIEWPORT: Include <meta name="viewport" content="width=${width.replaceAll('px', '')}"> in the <head>.
9. Return only the HTML starting with <!DOCTYPE html>.
10. Do NOT wrap the output in markdown code fences.
''';
  }

  String _stripMarkdownFences(String raw) {
    return raw
        .replaceAll(RegExp(r'^```html\s*', multiLine: true), '')
        .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
        .trim();
  }
}
