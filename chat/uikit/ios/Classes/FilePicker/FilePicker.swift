import Foundation
import UIKit
import UniformTypeIdentifiers
import os.log

/// 控制系统文档选择方式和应用收到临时副本后的保留范围。
public struct FilePickerConfig {
    /// 单次允许保留的最大文档数量。
    var maxCount: Int = 1
    /// 为空时允许选择任意文档类型。
    var allowedTypes: [String] = []
    /// 普通文件选择页允许只保留前几项，其他入口交由 Flutter 校验整批。
    var keepFirstOnOverflow = false
    
    public init(maxCount: Int = 1, allowedTypes: [String] = []) {
        self.maxCount = maxCount
        self.allowedTypes = allowedTypes
    }
}

/// 接收系统文档选择器导入的临时副本，将其保留到发送结束后仍可读取的位置。
public class FilePicker: NSObject, UIDocumentPickerDelegate {
    private let logger = Logger(subsystem: "FilePicker", category: "Core")
    
    /// 同一时刻只处理一个文档选择请求。
    public static let shared = FilePicker()
    
    /// 返回已保留的应用内路径，顺序与系统结果一致。
    public var onFilePicked: ((_ filePaths: [String]) -> Void)?
    /// 用户取消时不替换原有文件。
    public var onCanceled: (() -> Void)?
    /// 系统已返回文档，但无法保留完整选择时通知调用方重新选择。
    public var onImportFailed: (() -> Void)?
    
    private weak var presentingViewController: UIViewController?
    /// 本次选择的参数，在系统返回临时文档后决定导入范围。
    private var currentConfig: FilePickerConfig?
    /// 仅在成功回调中读取，标记本批是否因超限省略了后续文档。
    private(set) var didTruncateSelection = false
    
    private override init() {
        super.init()
    }
    
    /// 以导入模式打开文档选择器，文件由系统提供临时副本。
    public func pickFiles(config: FilePickerConfig) {
        logger.info("pickFiles called with maxCount: \(config.maxCount)")
        
        self.currentConfig = config
        
        // Get root view controller - iOS 13+ compatible
        //
        // 获取根视图控制器 - 兼容 iOS 13+
        guard let rootViewController = getRootViewController() else {
            logger.error("No root view controller found")
            onCanceled?()
            return
        }
        
        self.presentingViewController = rootViewController
        
        // Create document picker
        //
        // 创建文档选择器
        let documentPicker: UIDocumentPickerViewController
        
        if #available(iOS 14.0, *) {
            let contentTypes = getContentTypes(from: config.allowedTypes)
            // Use asCopy: true to enable file selection and copy mode
            // Without asCopy: true, the picker opens files for viewing instead of selecting
            //
            // 使用 asCopy: true 启用文件选择和复制模式 没有 asCopy: true 时，选择器会打开文件进行查看，而不是选择
            documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        } else {
            let documentTypes = config.allowedTypes.isEmpty ? ["public.item"] : config.allowedTypes
            documentPicker = UIDocumentPickerViewController(documentTypes: documentTypes, in: .import)
        }
        
        documentPicker.delegate = self
        documentPicker.allowsMultipleSelection = config.maxCount > 1
        
        // Present on main thread
        //
        // 在主线程呈现
        DispatchQueue.main.async { [weak self] in
            self?.presentingViewController?.present(documentPicker, animated: true)
        }
    }
    
    // MARK: - UIDocumentPickerDelegate
    
    /// 按系统返回顺序导入文件，超出名额的临时副本不移入应用文档目录。
    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        logger.info("Picked \(urls.count) documents")
        
        var filePaths: [String] = []
        
        // 限制应用接管的副本数，不对原始文档执行删除或移动操作。
        let limit = currentConfig?.keepFirstOnOverflow == true ? currentConfig?.maxCount : nil
        let selected = urls.prefix(max(0, limit ?? urls.count))
        for url in selected {
            let securityScoped = url.startAccessingSecurityScopedResource()
            defer {
                if securityScoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            
            do {
                filePaths.append(try retainImportedFile(url: url))
            } catch {
                // 多选作为一批交还，失败时只清理本次已接管的导入副本。
                for path in filePaths {
                    try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent())
                }
                logger.error("保留导入文件失败: \(error.localizedDescription)")
                onImportFailed?()
                return
            }
        }
        
        if filePaths.isEmpty {
            logger.warning("No files were successfully copied")
            onCanceled?()
        } else {
            didTruncateSelection = selected.count < urls.count
            onFilePicked?(filePaths)
        }
    }
    
    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        logger.info("Document picker was cancelled")
        onCanceled?()
    }
    
    // MARK: - Helper Methods
    //
    // 标记: - 辅助方法
    
    private func getRootViewController() -> UIViewController? {
        var rootViewController: UIViewController?
        
        if #available(iOS 13.0, *) {
            // iOS 13+ 使用 scene-based approach
            if let windowScene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
               let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                rootViewController = keyWindow.rootViewController
            } else {
                // Fallback to first window
                //
                // 回退到第一个窗口
                rootViewController = UIApplication.shared.windows.first?.rootViewController
            }
        } else {
            // iOS 12 及以下
            rootViewController = UIApplication.shared.keyWindow?.rootViewController
        }
        
        // Find the topmost presented view controller
        //
        // 找到最顶部的呈现视图控制器
        return getTopmostViewController(from: rootViewController)
    }
    
    /// Recursively find the topmost presented view controller
    ///
    /// 递归查找最顶部的呈现视图控制器
    private func getTopmostViewController(from viewController: UIViewController?) -> UIViewController? {
        guard let vc = viewController else { return nil }
        
        if let presented = vc.presentedViewController {
            return getTopmostViewController(from: presented)
        }
        
        if let navigationController = vc as? UINavigationController {
            return getTopmostViewController(from: navigationController.visibleViewController)
        }
        
        if let tabBarController = vc as? UITabBarController {
            return getTopmostViewController(from: tabBarController.selectedViewController)
        }
        
        return vc
    }
    
    @available(iOS 14.0, *)
    private func getContentTypes(from allowedTypes: [String]) -> [UTType] {
        if allowedTypes.isEmpty {
            return [.item]
        }
        
        var contentTypes: [UTType] = []
        for typeString in allowedTypes {
            // Try to parse as UTType identifier
            //
            // 尝试解析为 UTType 标识符
            if let utType = UTType(typeString) {
                contentTypes.append(utType)
            } else if let utType = UTType(filenameExtension: typeString.replacingOccurrences(of: ".", with: "")) {
                contentTypes.append(utType)
            }
        }
        
        return contentTypes.isEmpty ? [.item] : contentTypes
    }
    
    /// 两种系统选择器配置均为导入模式；移动的是应用临时副本，原始文档由提供方保管。
    private func retainImportedFile(url: URL) throws -> String {
        let manager = FileManager.default
        let documents = try manager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        // 每份副本有独立目录，即使多选同名文档也保留原名。
        let directory = documents.appendingPathComponent("files", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(url.lastPathComponent)
        do {
            try manager.moveItem(at: url, to: destination)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
        return destination.path
    }
}
